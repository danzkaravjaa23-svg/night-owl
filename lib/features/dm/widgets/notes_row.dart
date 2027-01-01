import '../../profile/widgets/block_report_sheet.dart';
import '../../../core/widgets/content_review_notice.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/note_service.dart';
import '../../post/services/content_publication.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/sculpted_icon.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../core/services/screen_cache.dart';
import '../../../core/services/supabase_service.dart';
import '../../../models/user_profile.dart';
import '../../../core/l10n/tr.dart';

/// Note үүссэн хугацааг "Xм/Xц/Xө өмнө" болгож харуулна
String _noteTimeAgo(String? iso) {
  if (iso == null) return '';
  final dt = DateTime.tryParse(iso);
  if (dt == null) return '';
  final diff = DateTime.now().toUtc().difference(dt.toUtc());
  if (diff.isNegative || diff.inMinutes < 1) return tr('дөнгөж сая');
  if (diff.inMinutes < 60) return tr('{0}м өмнө', [diff.inMinutes]);
  if (diff.inHours < 24) return tr('{0}ц өмнө', [diff.inHours]);
  return tr('{0}ө өмнө', [diff.inDays]);
}

/// Width of one note cell and of the text inside its bubble.
const double _noteCellWidth = 104;
const double _noteBubblePadH = 10;
const double _noteBubblePadV = 7;

/// How far the bubble's tail reaches down towards the avatar.
const double _noteTailDrop = 6;

/// Something to begin a note with, another one every hour: "leave a note"
/// gave nobody an idea. In my empty bubble (two short lines at most) and in
/// the field it opens.
String get notePrompt {
  final prompts = [
    tr('Өнөө орой хаана вэ?'),
    tr('Хамгийн амттай юм…'),
    tr('Толгойд эргэх дуу…'),
    tr('Хэн кофе уух вэ?'),
    tr('Яг одоо хүсэж байна…'),
    tr('Өнөөдрийн инээдэм…'),
    tr('Миний нууц авьяас…'),
    tr('Шөнө 3 цагийн бодол…'),
    tr('Хэн бүжиглэх вэ?'),
    tr('Энэ 7 хоногийн од…'),
    tr('Амралтаар юу хийх вэ?'),
    tr('Нэг үгээр өнөөдөр…'),
  ];
  return prompts[DateTime.now().millisecondsSinceEpoch ~/
      Duration.millisecondsPerHour %
      prompts.length];
}

TextStyle _noteBubbleStyle(Color color) =>
    AppTextStyles.bodyXs.copyWith(color: color, height: 1.15);

/// Height of the rail: avatar, name and the tallest note bubble on show, so a
/// rail of one-line notes leaves no empty band above the chats. Cells sit on
/// the bottom; bubbles grow upwards. Grows with the user's text size.
double _notesRailHeight(BuildContext context,
    [Iterable<Map<String, dynamic>?> notes = const []]) {
  final scaler = MediaQuery.textScalerOf(context);
  // Measured, not assumed: with large text even a short one wraps.
  double textHeight(String text) {
    final painter = TextPainter(
        text: TextSpan(
            text: text, style: _noteBubbleStyle(AppColors.textPrimary)),
        maxLines: 2,
        textDirection: TextDirection.ltr,
        textScaler: scaler)
      ..layout(maxWidth: _noteCellWidth - _noteBubblePadH * 2);
    final height = painter.height;
    painter.dispose();
    return height;
  }

  var bubble = textHeight(notePrompt);
  for (final note in notes) {
    if (note == null) continue;
    final text = (note['text'] as String? ?? '').trim();
    var height = textHeight(text.isEmpty ? notePrompt : text);
    if (note['venue_name'] != null) height += scaler.scale(11) * 1.2;
    if (height > bubble) bubble = height;
  }
  final name = scaler.scale(12) * 1.2;
  // 8: room for the bubble's soft shadow at the top; 4: avatar to name.
  return 8 + bubble + _noteBubblePadV * 2 + _noteTailDrop + 64 + 4 + name;
}

/// "5м", "3ц", "2ө" next to the name; the note's sheet shows the long form.
String _noteAgoShort(String? iso) {
  if (iso == null) return '';
  final dt = DateTime.tryParse(iso);
  if (dt == null) return '';
  final diff = DateTime.now().toUtc().difference(dt.toUtc());
  if (diff.isNegative || diff.inMinutes < 1) return tr('сая');
  if (diff.inMinutes < 60) return tr('{0}м', [diff.inMinutes]);
  if (diff.inHours < 24) return tr('{0}ц', [diff.inHours]);
  return tr('{0}ө', [diff.inDays]);
}

/// Instagram-маягийн Note мөр — DM жагсаалтын дээр. Note нь 24ц богино статус,
/// зөвхөн venue тэмдэглэж болно. Өөрийн bubble дарвал бичих/засах composer нээгдэнэ.
class NotesRow extends StatefulWidget {
  /// Cells shown before the notes in the same rail. Messages puts the
  /// "Яг Одоо" camera and unopened instants here, so the top of the screen is
  /// one row of faces instead of two.
  final Widget? leading;
  const NotesRow({super.key, this.leading});
  @override
  State<NotesRow> createState() => NotesRowState();
}

class NotesRowState extends State<NotesRow> {
  List<Map<String, dynamic>> _notes =
      []; // {user_id, username, avatar_url, text, venue_name}
  Map<String, dynamic>? _me; // өөрийн profile
  bool _loaded = false;
  int _loadGeneration = 0;
  String? _observedOwner;
  StreamSubscription<AuthState>? _auth;

  String get _myId => SupabaseService.currentUser?.id ?? '';

  @override
  void initState() {
    super.initState();
    _observedOwner = SupabaseService.currentUser?.id;
    _auth = SupabaseService.authStream.listen((state) {
      final owner = state.session?.user.id;
      if (!mounted || owner == _observedOwner) return;
      _observedOwner = owner;
      setState(() {
        _me = null;
        _notes = [];
        _loaded = false;
      });
      _load();
    });
    _load();
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    final me = _myId;
    bool current() => mounted && generation == _loadGeneration && me == _myId;
    try {
      Map<String, dynamic>? profile;
      // Өөрийн профайл
      if (me.isNotEmpty) {
        profile = await SupabaseService.client
            .from('profiles')
            .select('id, username, full_name, avatar_url')
            .eq('id', me)
            .maybeSingle();
        if (!current()) return;
      }
      // Зөвхөн сүүлийн 24 цагийн note (хугацаа дууссаныг харуулахгүй).
      // created_at нь timestamptz (UTC) тул харьцуулалтыг UTC-ээр хийнэ.
      final cutoff = DateTime.now()
          .toUtc()
          .subtract(const Duration(hours: 24))
          .toIso8601String();
      final data = await SupabaseService.client
          .from('notes')
          .select('id, user_id, text, venue_id, created_at, moderation_status')
          .gt('created_at', cutoff)
          .order('created_at', ascending: false)
          .limit(50);
      if (!current()) return;
      final rows = (data as List).cast<Map<String, dynamic>>();

      final userIds = rows.map((r) => r['user_id'] as String).toSet().toList();
      final venueIds =
          rows.map((r) => r['venue_id']).whereType<String>().toSet().toList();

      Map<String, Map<String, dynamic>> pmap = {};
      Map<String, String> vmap = {};
      if (userIds.isNotEmpty) {
        final profs = await SupabaseService.client
            .from('profiles')
            .select('id, username, full_name, avatar_url')
            .inFilter('id', userIds);
        if (!current()) return;
        pmap = {
          for (final p in (profs as List).cast<Map<String, dynamic>>())
            p['id'] as String: UserProfile.withShownName(p)
        };
      }
      if (venueIds.isNotEmpty) {
        final vs = await SupabaseService.client
            .from('venues')
            .select('id, name')
            .inFilter('id', venueIds);
        if (!current()) return;
        vmap = {
          for (final v in (vs as List).cast<Map<String, dynamic>>())
            v['id'] as String: v['name'] as String
        };
      }

      final list = rows.map((r) {
        final p = pmap[r['user_id']];
        return {
          'id': r['id'],
          'moderation_status': r['moderation_status'],
          'user_id': r['user_id'],
          'username': p?['username'] ?? 'User',
          'avatar_url': p?['avatar_url'],
          'text': r['text'],
          'venue_id': r['venue_id'],
          'venue_name': r['venue_id'] != null ? vmap[r['venue_id']] : null,
          'created_at': r['created_at'],
        };
      }).toList();
      // Өөрийн note-г эхэнд
      list.sort((a, b) =>
          (a['user_id'] == me ? 0 : 1) - (b['user_id'] == me ? 0 : 1));

      if (current()) {
        setState(() {
          _me = profile;
          _notes = list;
          _loaded = true;
        });
      }
    } catch (_) {
      if (current()) setState(() => _loaded = true);
    }
  }

  @override
  void dispose() {
    _loadGeneration++;
    _auth?.cancel();
    super.dispose();
  }

  /// Гадаад (DM list refresh) дуудлагаас notes мөрийг дахин ачаална
  void reload() => _load();

  Map<String, dynamic>? get _myNote {
    for (final n in _notes) {
      if (n['user_id'] == _myId) return n;
    }
    return null;
  }

  Future<void> _openComposer() async {
    // showAppSheet (DS-02): root navigator дээр нээгдэж dock-ийг бүрхэнэ;
    // өнгө, радиус, бариулыг bottomSheetTheme өгнө.
    final saved = await showAppSheet<bool>(
      context: context,
      builder: (_) => _NoteComposer(existing: _myNote),
    );
    if (saved == true && mounted) _load();
  }

  // Бусдын note-г бүрэн харуулах (текст + venue + Мессеж)
  void _showNoteDetail(Map<String, dynamic> n) {
    final username = (n['username'] as String).replaceAll('@', '');
    final ago = _noteTimeAgo(n['created_at'] as String?);
    // Бариулыг theme зурна. Sheet-ийг зөвхөн sheetCtx-ээр хааж, дараа нь
    // мөрийн context-оор чат руу шилжинэ.
    showAppSheet<void>(
      context: context,
      // Scrolls so a long note or large text never pushes the reply button
      // off screen.
      builder: (sheetCtx) => SafeArea(
          top: false,
          child: SingleChildScrollView(
              child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    AppAvatar(
                        imageUrl: n['avatar_url'] as String?,
                        initial: username.isNotEmpty
                            ? username[0].toUpperCase()
                            : '?',
                        size: 40),
                    const SizedBox(width: 10),
                    // Sheet-ийн гарчиг: зохиогч + хугацаа (AppSheetHeader-ийн
                    // title/caption token, header semantics).
                    Expanded(
                        child: AppSheetHeader(
                            title: '@$username',
                            subtitle: ago.isEmpty ? null : ago,
                            padding: EdgeInsets.zero)),
                  ]),
                  const SizedBox(height: 14),
                  // Бүрэн текст
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                        color: AppColors.bgSurface,
                        borderRadius: BorderRadius.circular(AppRadii.md)),
                    child: Text(n['text'] as String? ?? '',
                        style: AppTextStyles.bodyLg
                            .copyWith(color: AppColors.textPrimary)),
                  ),
                  if (n['venue_name'] != null) ...[
                    const SizedBox(height: 10),
                    Row(children: [
                      SculptedIcon(AppIcons.venue,
                          size: 16, color: AppColors.warning),
                      const SizedBox(width: 6),
                      Expanded(
                          child: Text(n['venue_name'] as String,
                              style: AppTextStyles.bodyMd
                                  .copyWith(color: AppColors.textPrimary))),
                    ]),
                  ],
                  if (n['id'] is String)
                    TextButton.icon(
                        onPressed: () => showReportSheet(sheetCtx,
                            targetType: 'note', targetId: n['id'] as String),
                        icon: const Icon(Icons.flag_outlined),
                        label: Text(tr('Note-г мэдээлэх'))),
                  const SizedBox(height: 18),
                  // Primary товч — нэгдсэн GradientButton (DS-03)
                  GradientButton(
                    label: tr('Note-д хариулах'),
                    onPressed: () {
                      Navigator.of(sheetCtx).pop();
                      final note = (n['text'] as String? ?? '').trim();
                      final q = note.isEmpty
                          ? ''
                          : '?note=${Uri.encodeComponent(note)}';
                      context.push('/dm/${n['user_id']}$q');
                    },
                  ),
                ]),
          ))),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Ачааллаж байх үед мөрийн өндрийг хадгалж, skeleton харуулна —
    // ингэснээр search bar / жагсаалт доош "үсрэхгүй".
    if (!_loaded) return _NotesRowSkeleton(leading: widget.leading);
    final mine = _myNote;
    final others = _notes.where((n) => n['user_id'] != _myId).toList();

    return Container(
      padding: const EdgeInsets.only(top: 4, bottom: 6),
      child: SizedBox(
        height: _notesRailHeight(context, [mine, ...others]),
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          children: [
            if (widget.leading != null) widget.leading!,
            // Өөрийн note (эсвэл "Note үлдээх")
            _NoteBubble(
              avatarUrl: _me?['avatar_url'] as String?,
              username: tr('Та'),
              noteText: mine?['text'] as String?,
              venueName: mine?['venue_name'] as String?,
              createdAt: mine?['created_at'] as String?,
              isMine: true,
              onTap: _openComposer,
            ),
            for (final n in others)
              _NoteBubble(
                avatarUrl: n['avatar_url'] as String?,
                username: (n['username'] as String).replaceAll('@', ''),
                noteText: n['text'] as String?,
                venueName: n['venue_name'] as String?,
                createdAt: n['created_at'] as String?,
                isMine: false,
                onTap: () => _showNoteDetail(n),
              ),
          ],
        ),
      ),
    );
  }
}

class _NoteBubble extends StatelessWidget {
  final String? avatarUrl;
  final String username;
  final String? noteText;
  final String? venueName;
  final String? createdAt;
  final bool isMine;
  final VoidCallback onTap;
  const _NoteBubble({
    required this.avatarUrl,
    required this.username,
    required this.noteText,
    required this.venueName,
    required this.createdAt,
    required this.isMine,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final initial = username.isNotEmpty ? username[0].toUpperCase() : '?';
    final hasNote = noteText != null && (noteText as String).trim().isNotEmpty;
    final bubbleText = hasNote ? noteText! : (isMine ? notePrompt : '');
    final ago = hasNote ? _noteAgoShort(createdAt) : '';
    return _Pressable(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: SizedBox(
            width: _noteCellWidth,
            // Cells sit on the rail's bottom: every avatar is on one line and
            // a longer note grows upwards.
            child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
              // Bubble — хүрээгүй зөөлөн бөмбөлөг: Day цагаан + сүүдэр,
              // Night сууриас нэг шат цайвар. Сүүл нь avatar руу заана.
              Container(
                constraints: const BoxConstraints(
                    maxWidth: _noteCellWidth, minWidth: 44),
                padding: const EdgeInsets.symmetric(
                    horizontal: _noteBubblePadH, vertical: _noteBubblePadV),
                decoration: BoxDecoration(
                    color: AppColors.control,
                    borderRadius: AppRadii.mdR,
                    boxShadow: AppColors.shadowSoft),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(bubbleText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: _noteBubbleStyle(hasNote
                          ? AppColors.textPrimary
                          : AppColors.textTertiary)),
                  if (venueName != null)
                    // Газрын тэмдэг — emoji биш AppIcons.venue (DS-09).
                    // AppColors.warning: Night шар, Day бараан алтан (AA).
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(AppIcons.venue, size: 12, color: AppColors.warning),
                      const SizedBox(width: 2),
                      Flexible(
                          child: Text(venueName!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.bodyXs.copyWith(
                                  color: AppColors.warning,
                                  fontSize: 11,
                                  height: 1.2))),
                    ]),
                ]),
              ),
              // Сүүл: бөмбөлгийн доод ирмэгээс цухуйсан жижиг ромбо.
              SizedBox(
                  height: _noteTailDrop,
                  child: OverflowBox(
                      maxHeight: 10,
                      alignment: Alignment.topCenter,
                      child: Transform.translate(
                          offset: const Offset(0, -5),
                          child: Transform.rotate(
                              angle: math.pi / 4,
                              child: Container(
                                  width: 10,
                                  height: 10,
                                  decoration: BoxDecoration(
                                      color: AppColors.control,
                                      borderRadius: BorderRadius.circular(
                                          AppRadii.sm / 4))))))),
              // Story-rail 64 avatar — note-той бол storyRingGradient ринг
              Stack(clipBehavior: Clip.none, children: [
                if (isMine && !hasNote)
                  // "Note үлдээх" — зөөлөн gradient ринг + "+" badge
                  Container(
                      padding: const EdgeInsets.all(2),
                      decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: AppColors.accentGradientSoft),
                      child: Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                              shape: BoxShape.circle, color: AppColors.bgBase),
                          child: AppAvatar(
                              imageUrl: avatarUrl, initial: initial, size: 56)))
                else
                  AppAvatar(
                      imageUrl: avatarUrl,
                      initial: initial,
                      size: 64,
                      showRing: hasNote),
                if (isMine && !hasNote)
                  Positioned(
                      right: -2,
                      bottom: -2,
                      child: Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: AppColors.accentGradient,
                              border:
                                  Border.all(color: AppColors.bgBase, width: 2),
                              boxShadow: [
                                BoxShadow(
                                    color: AppColors.accentStart
                                        .withValues(alpha: 0.5),
                                    blurRadius: 10,
                                    spreadRadius: -1),
                              ]),
                          child: const SculptedIcon(AppIcons.add,
                              color: Colors.white, size: 12, onDark: true))),
              ]),
              const SizedBox(height: 4),
              // Нэр ба богино хугацаа нэг мөрөнд ("navch · 3ц") — доод ирмэг
              // бүх нүдэнд ижил тул avatar-ууд нэг шугаманд сууна.
              SizedBox(
                  width: 100,
                  child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                            child: Text(username,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyles.bodyXs.copyWith(
                                    color: AppColors.textSecondary,
                                    height: 1.2))),
                        if (ago.isNotEmpty)
                          Text(' · $ago',
                              maxLines: 1,
                              style: AppTextStyles.bodyXs.copyWith(
                                  color: AppColors.textTertiary, height: 1.2)),
                      ])),
            ])),
      ),
    );
  }
}

/// A note that was begun and not shared, for the next time the sheet opens. In
/// memory only, like the words in the field of a chat.
final _begun =
    ScreenCache<({String text, String? venueId, String? venueName})>(
        capacity: 1);

/// Note бичих/засах — текст + (зөвхөн) venue тэмдэглэх
class _NoteComposer extends ConsumerStatefulWidget {
  final Map<String, dynamic>? existing;
  const _NoteComposer({this.existing});
  @override
  ConsumerState<_NoteComposer> createState() => _NoteComposerState();
}

class _NoteComposerState extends ConsumerState<_NoteComposer> {
  late final TextEditingController _ctrl;
  String? _venueId;
  String? _venueName;
  bool _busy = false;
  bool _stale = false;
  bool _done = false; // shared or deleted

  /// Хадгалж/устгаж чадаагүй үеийн алдаа — sheet дотор, товчны дээр
  /// харуулна (root sheet нээлттэй үед SnackBar sheet-ийн ДООР зурагддаг).
  /// Дахин оролдоход арилна.
  String? _error;
  late final NoteService _service;
  late final PublicationSession _session;
  StreamSubscription<void>? _auth;
  ModalRoute<dynamic>? _pickerRoute;

  String? get _key => ScreenCache.key(_session.ownerId, 'note');

  @override
  void initState() {
    super.initState();
    _service = ref.read(noteServiceProvider);
    _session = _service.captureSession();
    final shared = widget.existing;
    final begun = _begun.get(_key) ??
        (
          text: shared?['text'] as String? ?? '',
          venueId: shared?['venue_id'] as String?,
          venueName: shared?['venue_name'] as String?,
        );
    _ctrl = TextEditingController(text: begun.text);
    _venueId = begun.venueId;
    _venueName = begun.venueName;
    _auth = _service.sessionChanges
        .listen((_) => _checkSession(), onError: (Object _) => _checkSession());
  }

  void _checkSession() {
    scheduleMicrotask(() {
      if (!mounted || _session.isCurrent) return;
      _ctrl.clear();
      final picker = _pickerRoute;
      if (picker?.isActive == true) picker!.navigator?.removeRoute(picker);
      setState(() {
        _stale = true;
        _venueId = null;
        _venueName = null;
      });
    });
  }

  Future<void> _pickVenue() async {
    if (_busy || !_session.isCurrent) return;
    // showAppSheet: composer-ийн дээр root navigator-т давхарлана; өнгө,
    // радиус, бариулыг bottomSheetTheme өгнө.
    final v = await showAppSheet<Map<String, dynamic>>(
      context: context,
      builder: (ctx) {
        _pickerRoute = ModalRoute.of(ctx);
        return const _VenueSearchSheet();
      },
    );
    _pickerRoute = null;
    if (v != null && mounted && _session.isCurrent) {
      setState(() {
        _venueId = v['id'] as String;
        _venueName = v['name'] as String;
      });
    }
  }

  Future<void> _save() => _submit(deleting: false);
  Future<void> _delete() => _submit(deleting: true);

  Future<void> _submit({required bool deleting}) async {
    if (_busy || !_session.isCurrent || _stale) return;
    final text = _ctrl.text.trim();
    if (!deleting && text.isEmpty) return;
    final venue = _venueId;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      String? status;
      if (deleting) {
        await _service.delete(_session);
      } else {
        status = await _service.save(_session, text, venue);
      }
      if (mounted && _session.isCurrent) {
        if (!deleting) {
          showPublicationFeedback(context, SavedContentKind.note, status);
        }
        _done = true;
        Navigator.of(context).pop(true);
      }
    } catch (_) {
      if (mounted && _session.isCurrent) {
        setState(() => _error =
            tr('Өөрчлөлтийг баталгаажуулж чадсангүй. Дахин оролдоно уу.'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    // Back, a pull and a tap beside the sheet all close it.
    if (_session.isCurrent) {
      final text = _ctrl.text.trim(), shared = widget.existing;
      final same = text == shared?['text'] && _venueId == shared?['venue_id'];
      if (_done || text.isEmpty || same) {
        _begun.remove(_key);
      } else {
        _begun.put(
            _key, (text: text, venueId: _venueId, venueName: _venueName));
      }
    }
    _auth?.cancel();
    _session.close();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_stale || !_session.isCurrent) {
      // Full width: the M3 sheet's width is loose.
      return SafeArea(
          child: SizedBox(
              width: double.infinity,
              child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                      tr('Нэвтрэх хаяг өөрчлөгдсөн байна. Note-оо дахин нээнэ үү.'),
                      textAlign: TextAlign.center))));
    }
    final editing = widget.existing != null;
    return Padding(
      padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
          left: AppSpacing.page,
          right: AppSpacing.page),
      // The theme's drag handle (showDragHandle) is the grabber.
      child: SafeArea(
          top: false,
          // Багтахгүй үед (жижиг дэлгэц + гар + том фонт) агуулга гүйлгэгдэнэ;
          // reverse тул алдаа ба "Хуваалцах" гарын яг дээр харагдсаар байна.
          // Багтвал sheet агуулгынхаа өндөртэй хэвээр.
          child: SingleChildScrollView(
              reverse: true,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            // Sheet-ийн гарчгийн мөр (DS-02): гарчиг, талбар, товч бүгд
            // хуудасны 20px gutter дээр.
            AppSheetHeader(
                title: tr('Note үлдээх'),
                subtitle: tr('Найзууд чинь 24 цаг харна'),
                padding: const EdgeInsetsDirectional.only(bottom: AppSpacing.x3)),
            ContentReviewNotice(
                status: widget.existing?['moderation_status'] as String? ??
                    'approved'),
            TextField(
              controller: _ctrl,
              readOnly: _busy,
              autofocus: true,
              maxLength: 100,
              maxLines: 3,
              style:
                  AppTextStyles.bodyMd.copyWith(color: AppColors.textPrimary),
              decoration: InputDecoration(
                  hintText: notePrompt,
                  hintStyle: AppTextStyles.bodyMd
                      .copyWith(color: AppColors.textTertiary),
                  filled: true,
                  fillColor: AppColors.bgSurface,
                  border: OutlineInputBorder(
                      borderRadius: AppRadii.mdR,
                      borderSide: BorderSide.none)),
            ),
            const SizedBox(height: 8),
            // Зөвхөн venue тэмдэглэх
            _Pressable(
              onTap: _busy ? null : _pickVenue,
              // The row stays 46pt tall; with a venue set, the clear button's
              // 44pt box replaces the vertical/right padding.
              child: Container(
                width: double.infinity,
                constraints: const BoxConstraints(minHeight: 46),
                padding:
                    EdgeInsets.fromLTRB(14, 1, _venueName != null ? 2 : 14, 1),
                // Хүрээгүй: сонгосон газар accent өнгөөр бага зэрэг будагдана.
                decoration: BoxDecoration(
                    color: _venueName != null
                        ? Color.alphaBlend(
                            AppColors.accentStart.withValues(alpha: .12),
                            AppColors.bgSurface)
                        : AppColors.bgSurface,
                    borderRadius: AppRadii.mdR),
                child: Row(children: [
                  SculptedIcon(AppIcons.venue,
                      size: 18,
                      color: _venueName != null
                          ? AppColors.accentText
                          : AppColors.textSecondary),
                  const SizedBox(width: 8),
                  // Own vertical padding: the row's padding is only 1pt so the
                  // 44pt clear box fits, but wrapped names must not touch the border.
                  Expanded(
                      child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          child: Text(
                              _venueName ?? tr('Газар тэмдэглэх (заавал биш)'),
                              style: AppTextStyles.bodyMd.copyWith(
                                  color: _venueName != null
                                      ? AppColors.textPrimary
                                      : AppColors.textSecondary)))),
                  if (_venueName != null)
                    _Pressable(
                        onTap: _busy
                            ? null
                            : () => setState(() {
                                  _venueId = null;
                                  _venueName = null;
                                }),
                        child: Semantics(
                            button: true,
                            label: tr('Газрыг арилгах'),
                            child: SizedBox(
                                width: 44,
                                height: 44,
                                child: Center(
                                    child: SculptedIcon(AppIcons.close,
                                        size: 16,
                                        color: AppColors.textTertiary))))),
                ]),
              ),
            ),
            const SizedBox(height: 16),
            if (_error != null)
              Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Semantics(
                      liveRegion: true,
                      child: Text(_error!,
                          textAlign: TextAlign.center,
                          style: AppTextStyles.bodySm
                              .copyWith(color: AppColors.danger)))),
            Row(children: [
              if (editing)
                Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: _Pressable(
                        onTap: _busy ? null : _delete,
                        child: Container(
                            height: 52,
                            padding: const EdgeInsets.symmetric(horizontal: 18),
                            decoration: BoxDecoration(
                                color: AppColors.bgSurface,
                                borderRadius: AppRadii.pillR),
                            alignment: Alignment.center,
                            child: SculptedIcon(Icons.delete_outline,
                                color: AppColors.danger)))),
              // Primary товч — нэгдсэн GradientButton (DS-03); хүлээх үед
              // owl + нэр хэвээр, давхар дарахыг өөрөө хаана.
              Expanded(
                  child: GradientButton(
                      label: tr('Хуваалцах'), busy: _busy, onPressed: _save)),
            ]),
          ]))),
    );
  }
}

/// Venue хайх sheet (note-д зориулсан)
class _VenueSearchSheet extends StatefulWidget {
  const _VenueSearchSheet();
  @override
  State<_VenueSearchSheet> createState() => _VenueSearchSheetState();
}

class _VenueSearchSheetState extends State<_VenueSearchSheet> {
  List<Map<String, dynamic>> _results = [];
  bool _loading = false;
  // The places could not be read: said as it is, with a way to try again
  // ("no place found" would be untrue).
  bool _failed = false;
  int _searchGeneration = 0;
  String _query = '';
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _search('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  // Asked once the typing rests, not at every letter.
  void _onChanged(String q) {
    _query = q;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () => _search(q));
  }

  Future<void> _search(String q) async {
    final generation = ++_searchGeneration;
    setState(() => _loading = true);
    List<Map<String, dynamic>> results;
    var failed = false;
    try {
      var query =
          SupabaseService.client.from('venues').select('id, name, district');
      if (q.isNotEmpty) query = query.ilike('name', '%$q%');
      final data = await query.limit(30);
      results = (data as List).cast<Map<String, dynamic>>();
    } catch (_) {
      results = [];
      failed = true;
    }
    if (!mounted || generation != _searchGeneration) return;
    setState(() {
      _results = results;
      _loading = false;
      _failed = failed;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
          left: AppSpacing.page,
          right: AppSpacing.page),
      // The theme's drag handle (showDragHandle) is the grabber.
      child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            // Sheet-ийн гарчгийн мөр (DS-02): гарчиг ба талбар хуудасны
            // 20px gutter дээр.
            AppSheetHeader(
                title: tr('Газар сонгох'),
                padding: const EdgeInsetsDirectional.only(bottom: AppSpacing.x3)),
            TextField(
              autofocus: true,
              onChanged: _onChanged,
              style:
                  AppTextStyles.bodyMd.copyWith(color: AppColors.textPrimary),
              decoration: InputDecoration(
                  hintText: tr('Газар хайх...'),
                  prefixIcon: SculptedIcon(AppIcons.search,
                      color: AppColors.textTertiary),
                  filled: true,
                  fillColor: AppColors.bgSurface,
                  isDense: true,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppRadii.md),
                      borderSide: BorderSide.none)),
            ),
            const SizedBox(height: 8),
            // Зай байвал 320; жижиг дэлгэц дээр гар нээлттэй үед overflow
            // болохын оронд жагсаалт намсна.
            Flexible(
                child: SizedBox(
                    height: 320,
                    // What was found stays while the next search runs, so
                    // the list does not blink at every letter.
                    child: _loading && _results.isEmpty
                        ? Center(
                            child: CircularProgressIndicator(
                                color: AppColors.accentText, strokeWidth: 2))
                        : _failed
                            ? Center(
                                child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                    Text(tr('Газруудыг ачаалж чадсангүй'),
                                        textAlign: TextAlign.center,
                                        style: AppTextStyles.bodyMd.copyWith(
                                            color: AppColors.textSecondary)),
                                    TextButton(
                                        onPressed: () => _search(_query),
                                        child: Text(tr('Дахин оролдох'))),
                                  ]))
                            : _results.isEmpty
                            ? Center(
                                child: Text(tr('Газар олдсонгүй##No places found'),
                                    style: AppTextStyles.bodyMd.copyWith(
                                        color: AppColors.textSecondary)))
                            : ListView.builder(
                                // Scrolling the places puts the keyboard
                                // away: on a small phone it covers them.
                                keyboardDismissBehavior:
                                    ScrollViewKeyboardDismissBehavior.onDrag,
                                itemCount: _results.length,
                                itemBuilder: (_, i) {
                                  final r = _results[i];
                                  return ListTile(
                                    leading: SculptedIcon(AppIcons.venue,
                                        color: AppColors.accentText),
                                    title: Text(r['name'] as String? ?? '',
                                        style: AppTextStyles.bodyMd.copyWith(
                                            color: AppColors.textPrimary)),
                                    subtitle: r['district'] != null
                                        ? Text(r['district'] as String,
                                            style: AppTextStyles.bodyXs
                                                .copyWith(
                                                    color: AppColors
                                                        .textSecondary))
                                        : null,
                                    onTap: () => Navigator.of(context).pop(r),
                                  );
                                }))),
            const SizedBox(height: 12),
          ])),
    );
  }
}

/// Web дээр hover cursor + дарахад бага зэрэг агших мэдрэмжтэй wrapper.
/// (Локал — гадны area-д хамааралгүй.)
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
    final enabled = widget.onTap != null;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      // A screen reader says "button" for what can be tapped.
      child: Semantics(
        button: enabled ? true : null,
        child: GestureDetector(
          onTap: widget.onTap,
          onTapDown: enabled ? (_) => setState(() => _down = true) : null,
          onTapUp: enabled ? (_) => setState(() => _down = false) : null,
          onTapCancel: enabled ? () => setState(() => _down = false) : null,
          behavior: HitTestBehavior.opaque,
          child: AnimatedScale(
            scale: _down ? 0.96 : 1,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Notes мөрийн skeleton — үсгийн хэмжээнд таарсан өндрийг хадгална.
// The shared pulse: the same rhythm as every other loading page, and still
// for someone who turned motion off.
class _NotesRowSkeleton extends StatelessWidget {
  final Widget? leading;
  const _NotesRowSkeleton({this.leading});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.only(top: 4, bottom: 6),
      child: SizedBox(
        height: _notesRailHeight(context),
        child: ListView(
          scrollDirection: Axis.horizontal,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          children: [
            if (leading != null) leading!,
            // One pulse for the four cells; "my note" beside them stays lit.
            const SkeletonPulse(
                child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  _NoteSkeletonCell(),
                  _NoteSkeletonCell(),
                  _NoteSkeletonCell(),
                  _NoteSkeletonCell(),
                ])),
          ],
        ),
      ),
    );
  }
}

class _NoteSkeletonCell extends StatelessWidget {
  const _NoteSkeletonCell();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: SizedBox(
            width: _noteCellWidth,
            child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
              Container(
                  height: 28,
                  width: 72,
                  decoration: BoxDecoration(
                      color: AppColors.bgSurface, borderRadius: AppRadii.mdR)),
              const SizedBox(height: _noteTailDrop),
              Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle, color: AppColors.bgSurface)),
              const SizedBox(height: 7),
              Container(
                  height: 9,
                  width: 60,
                  decoration: BoxDecoration(
                      color: AppColors.bgSurface, borderRadius: AppRadii.smR)),
              const SizedBox(height: 3),
            ])),
      );
}
