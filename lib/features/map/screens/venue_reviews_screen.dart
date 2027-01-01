import '../../profile/widgets/block_report_sheet.dart';
import '../../../core/widgets/dark_system_ui.dart';
import '../../../core/widgets/content_review_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/router/app_router.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../core/services/supabase_service.dart';
import '../../events/providers/event_provider.dart'
    show EventItem, eventClock, upcomingSince;
import '../../events/widgets/events_rail.dart' show showEventDetailSheet;
import '../providers/venue_provider.dart';
import '../services/place_reviews.dart';
import '../widgets/place_reviews_sheet.dart';
import '../../../models/venue.dart';
import '../../../core/l10n/tr.dart';

// Мянгатын таслалтай үнэ (₮12,000)
String _fmtPrice(int n) {
  final s = n.toString();
  final b = StringBuffer();
  for (int i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return '₮$b';
}

// Үнэлгээний одод (AppColors.rating) — дүүргэсэн од зөөлөн glow-той
// (info card + review картад хамт)
Widget _starsRow(int n, {double size = 14}) =>
    Row(mainAxisSize: MainAxisSize.min, children: [
      for (int i = 1; i <= 5; i++)
        Icon(i <= n ? Icons.star_rounded : Icons.star_border_rounded,
            color: AppColors.rating,
            size: size)
    ]);

class VenueDetailScreen extends ConsumerStatefulWidget {
  final String venueId;
  const VenueDetailScreen({super.key, required this.venueId});
  @override
  ConsumerState<VenueDetailScreen> createState() => _VenueDetailScreenState();
}

class _VenueDetailScreenState extends ConsumerState<VenueDetailScreen> {
  Map<String, dynamic>? _venue;
  List<Map<String, dynamic>> _events = [];
  bool _loading = true;
  bool _error = false; // сүлжээ/RLS алдаа
  bool _notFound = false; // venue устсан / буруу id
  bool _checkinBusy = false;

  String? get _ownerId => _venue?['owner_id'] as String?;
  String get _myId => SupabaseService.currentUser?.id ?? '';

  @override
  void initState() {
    super.initState();
    _load();
    // Идэвхтэй check-in төлвөө сэргээнэ (нэг удаа, кэштэй)
    Future.microtask(() => ref.read(checkInProvider.notifier).loadCurrent());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = false;
      _notFound = false;
    });
    try {
      final v = await SupabaseService.client
          .from('venues')
          .select(
              'id, name, district, venue_type, description, cover_url, lat, lng, '
              'rating, review_count, owner_id, phone, open_time, close_time, moderation_status')
          .eq('id', widget.venueId)
          .maybeSingle()
          .timeout(const Duration(seconds: 15));
      final ev = await SupabaseService.client
          .from('events')
          .select(
              'id, title, description, cover_url, starts_at, price, organizer_id, moderation_status')
          .eq('venue_id', widget.venueId)
          .gte('starts_at', upcomingSince(DateTime.now()))
          .order('starts_at', ascending: true)
          .limit(10)
          .timeout(const Duration(seconds: 15));
      if (mounted) {
        setState(() {
          _venue = v;
          _notFound = v == null; // амжилттай хариу, гэхдээ ийм venue алга
          _events = (ev as List).cast<Map<String, dynamic>>();
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = true;
        });
        if (_venue != null) _message(tr('Шинэчилж чадсангүй'));
      }
    }
  }

  void _message(String message) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));

  Future<void> _call(String phone) async {
    try {
      if (await launchUrl(Uri.parse('tel:$phone'))) return;
    } catch (_) {
      // Android throws on a tablet that has nothing to call with.
    }
    if (mounted) _message(tr('Нээж чадсангүй'));
  }

  void _goBack() =>
      AppHeader.goBack(context, fallbackLocation: AppRoutes.explore);

  Future<void> _openDirections() async {
    if (_venue == null) return; // өгөгдөлгүй үед хоосон maps tab нээхгүй
    final venue = Venue.fromJson(_venue!);
    final name = _venue?['name'] as String? ?? '';
    // origin-г орхивол Google Maps хэрэглэгчийн одоогийн байршлыг ашиглана
    final dest =
        venue.hasLocation ? '${venue.lat},${venue.lng}' : tr('{0}, Улаанбаатар', [name]);
    try {
      final opened = await launchUrl(
          Uri.https('www.google.com', '/maps/dir/',
              {'api': '1', 'destination': dest}),
          mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(tr('Чиглэл нээж чадсангүй'))));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(tr('Чиглэл нээж чадсангүй'))));
      }
    }
  }

  void _openReviews() {
    showPlaceReviews(context,
            place: (id: widget.venueId),
            name: _venue?['name'] as String? ?? tr('Газар'))
        .then((_) {
      if (mounted) _load(); // хаагдахад дундаж шинэчлэх
    });
  }

  // ── Check-in / check-out toggle ──
  Future<void> _toggleCheckIn() async {
    if (_checkinBusy) return;
    final notifier = ref.read(checkInProvider.notifier);
    final checkedIn = ref.read(checkInProvider) == widget.venueId;
    setState(() => _checkinBusy = true);
    final err = checkedIn
        ? await notifier.checkOut(widget.venueId)
        : await notifier.checkIn(widget.venueId);
    if (!mounted) return;
    setState(() => _checkinBusy = false);
    _message(err ??
        (checkedIn
            ? tr('Та энэ газраас гарлаа')
            : tr('Тэмдэглэлээ (4 цаг). Таны нэр хэнд ч харагдахгүй.')));
  }

  @override
  Widget build(BuildContext context) {
    // Asked for together with the place: later they would push the events down.
    final reviews =
        ref.watch(placeReviewsProvider((id: widget.venueId))).valueOrNull;
    // Skeleton only on the first load: a refresh keeps the loaded page (and
    // its scroll offset / RefreshIndicator spinner) mounted until it settles.
    if (_loading && _venue == null) return _skeleton();
    if ((_error && _venue == null) || _notFound) return _problemView();

    final name = _venue?['name'] as String? ?? tr('Газар');
    final type = _venue?['venue_type'] as String?;
    final district = _venue?['district'] as String?;
    final desc = _venue?['description'] as String?;
    final cover = _venue?['cover_url'] as String?;
    // The server rates what was written under this id; the list also has the
    // reviews from before the place was registered.
    final rated = _venue?['review_count'] as int? ?? 0;
    final listed = reviews != null && reviews.count > rated ? reviews : null;
    final avg =
        listed?.average ?? (_venue?['rating'] as num?)?.toDouble() ?? 0.0;
    final count = listed?.count ?? rated;
    final checkedIn = ref.watch(checkInProvider) == widget.venueId;

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      body: RefreshIndicator(
        color: AppColors.accentText,
        backgroundColor: AppColors.bgElevated,
        onRefresh: () {
          ref.invalidate(placeReviewsProvider((id: widget.venueId)));
          return _load();
        },
        child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                  child: Stack(children: [
                // ── Hero зураг 280 — ард нь бүтэн өргөнөөр ──
                Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: DarkSystemUi(
                        child: SizedBox(
                        height: 280,
                        child: Stack(fit: StackFit.expand, children: [
                          cover != null
                              ? AuthorizedImage(
                                  imageUrl: cover,
                                  fit: BoxFit.cover,
                                  memCacheWidth: 1440,
                                  errorWidget: (_, __, ___) =>
                                      _coverFallback(type))
                              : _coverFallback(type),
                          // Доод scrim — хөвөгч карт руу зөөлөн уусна.
                          // Хуудасны дэвсгэр рүү уусдаг тул цайвар горимд cream өнгө рүү.
                          DecoratedBox(
                              decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      stops: const [0.4, 1.0],
                                      colors: AppColors.isDarkMode
                                          ? const [
                                              Colors.transparent,
                                              Color(0xE6050505)
                                            ]
                                          : [
                                              AppColors.bgBaseLight
                                                  .withValues(alpha: 0),
                                              AppColors.bgBaseLight
                                                  .withValues(alpha: 0.9)
                                            ]))),
                        ])))),
                // ── Контент — 240-с эхэлж info card hero дээр 40px давхарлана ──
                Padding(
                  padding: const EdgeInsets.only(top: 240),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 20),
                            child: _infoCard(
                                name, type, district, avg, count, checkedIn)),
                        ..._sections(desc, reviews),
                        const SizedBox(height: 40),
                      ]),
                ),
                // ── Дээд толгой (DS-06) — зураг дээрх буцах + чиглэл ──
                Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: AppHeader.media(
                        // A light photo hid the white buttons.
                        scrim: true,
                        fallbackLocation: AppRoutes.explore,
                        actions: [
                          GlassIconButton(
                              icon: Icons.directions_rounded,
                              onMedia: true,
                              tooltip: tr('Чиглэл'),
                              onTap: _openDirections),
                        ])),
              ])),
            ]),
      ),
    );
  }

  // ── Хөвөгч шилэн info card — hero-гийн доод ирмэг дээр давхарлана ──
  Widget _infoCard(String name, String? type, String? district, double avg,
      int count, bool checkedIn) {
    final micro = [
      if (type != null) Venue.typeLabelOf(type),
      if (district != null) district,
    ].join(' · ');
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.bgElevated.withValues(alpha: 0.72),
        borderRadius: AppRadii.lgR,
        boxShadow: AppColors.shadowCard,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.h2),
        if (micro.isNotEmpty) ...[
          const SizedBox(height: 4),
          // Газрын төрөл — emoji биш, AppIcons.venueType (DS-09)
          Row(children: [
            if (type != null) ...[
              Icon(AppIcons.venueType(type),
                  size: 14, color: AppColors.textTertiary),
              const SizedBox(width: 4),
            ],
            Expanded(
                child: Text(micro,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.labelSm.copyWith(
                        color: AppColors.textTertiary, letterSpacing: 0.3))),
          ]),
        ],
        const SizedBox(height: 10),
        // Дундаж үнэлгээ — одод + тоо
        Row(children: [
          _starsRow(avg.round(), size: 18),
          const SizedBox(width: 8),
          Text(avg.toStringAsFixed(1), style: AppTextStyles.h3),
          const SizedBox(width: 6),
          Flexible(
              child: Text(tr('({0} үнэлгээ)', [count]),
                  style: AppTextStyles.bodySm
                      .copyWith(color: AppColors.textSecondary))),
        ]),
        // Цагийн хуваарь + утас
        if (_venue?['open_time'] != null &&
            (_venue!['open_time'] as String).isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(children: [
            Icon(Icons.schedule, size: 15, color: AppColors.textSecondary),
            const SizedBox(width: 6),
            Text('${_venue!['open_time']} - ${_venue?['close_time'] ?? ''}',
                style: AppTextStyles.bodySm
                    .copyWith(color: AppColors.textPrimary)),
          ]),
        ],
        if (_venue?['phone'] != null &&
            (_venue!['phone'] as String).isNotEmpty) ...[
          const SizedBox(height: 8),
          _Tap(
            onTap: () => _call(_venue!['phone'] as String),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.phone, size: 15, color: AppColors.accentText),
              const SizedBox(width: 6),
              Text(_venue!['phone'] as String,
                  style: AppTextStyles.bodySm.copyWith(
                      color: AppColors.accentText,
                      fontWeight: FontWeight.w600)),
            ]),
          ),
        ],
        const SizedBox(height: 16),
        // ── Үйлдлүүд (DS-03): Check-in товч, доор нь Үнэлгээ (secondary) ──
        // Бүтэн өргөнтэй: хагас өргөнд шошгууд тасардаг байсан.
        _checkInButton(checkedIn),
        const SizedBox(height: 10),
        OutlineButton(
            label: tr('Үнэлгээ##Reviews'),
            icon: const Icon(Icons.star_outline_rounded, size: 18),
            onPressed: _openReviews),
        if (_ownerId != null && _ownerId != _myId) ...[
          const SizedBox(height: 10),
          OutlineButton(
              label: tr('Эзэнтэй чатлах'),
              icon: const Icon(AppIcons.message, size: 18),
              onPressed: () => context.push('/dm/$_ownerId')),
        ],
      ]),
    );
  }

  // ── Доорх section-ууд: танилцуулга, сэтгэгдэл, эвент ──
  List<Widget> _sections(String? desc, PlaceReviews? reviews) => [
        if (_ownerId == _myId)
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: ContentReviewNotice(
                  status:
                      _venue?['moderation_status'] as String? ?? 'approved')),
        if (_ownerId != _myId)
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: TextButton.icon(
                  onPressed: () => showReportSheet(context,
                      targetType: 'venue', targetId: widget.venueId),
                  icon: const Icon(Icons.flag_outlined),
                  label: Text(tr('Газрын мэдээллийг мэдээлэх')))),
        if (desc != null && desc.isNotEmpty) ...[
          _sectionHeader(tr('Танилцуулга##About')),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(desc,
                  style: AppTextStyles.bodyMd
                      .copyWith(color: AppColors.textPrimary, height: 1.5))),
        ],
        // АМЬДРАЛ — сүүлийн сэтгэгдлүүд (карт хэлбэрээр)
        _sectionHeader(tr('Амьдрал · Сэтгэгдэл'), onSeeAll: _openReviews),
        if (reviews == null || reviews.count == 0)
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: _Tap(
                onTap: _openReviews,
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                      color: AppColors.bgSurface,
                      borderRadius: AppRadii.lgR),
                  child: Row(children: [
                    Icon(Icons.rate_review_outlined,
                        color: AppColors.textTertiary, size: 22),
                    const SizedBox(width: 12),
                    Expanded(
                        // Not known yet, or the load failed: the window says
                        // which, and can try again.
                        child: Text(
                            reviews == null
                                ? tr('Сэтгэгдлүүдийг харах')
                                : tr('Сэтгэгдэл байхгүй — анхных нь бай!'),
                            style: AppTextStyles.bodySm
                                .copyWith(color: AppColors.textSecondary))),
                    Icon(AppIcons.forward, color: AppColors.neonCyan, size: 18),
                  ]),
                ),
              ))
        else
          for (final r in reviews.items.take(3))
            Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: _ReviewCard(review: r)),
        // ЭВЕНТҮҮД
        if (_events.isNotEmpty) ...[
          _sectionHeader(tr('Эвентүүд')),
          for (final e in _events)
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: _eventTile(e)),
        ],
      ];

  // Мөрийн өндөр 44 — "Бүгд →" холбоос хүрэхэд хангалттай талбайтай болно
  Widget _sectionHeader(String title, {VoidCallback? onSeeAll}) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
        child: SizedBox(
          height: 44,
          child: Row(children: [
            Expanded(
                child: Text(title.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.sectionLabel)),
            if (onSeeAll != null)
              _Tap(
                  behavior: HitTestBehavior.opaque,
                  onTap: onSeeAll,
                  child: Container(
                      height: 44,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.only(left: 16),
                      child: Text(tr('Бүгд →'),
                          style: AppTextStyles.labelSm.copyWith(
                              color: AppColors.neonCyan, letterSpacing: 0)))),
          ]),
        ),
      );

  // ── Ачаалж байх үеийн skeleton — шинэ layout-ын хэлбэрээр ──
  // The back button stays reachable while a slow load is pending (the custom
  // slide route has no iOS edge-swipe back).
  Widget _skeleton() => Scaffold(
        backgroundColor: AppColors.bgBase,
        body: Stack(children: [
          const Positioned.fill(
            child: SingleChildScrollView(
              physics: NeverScrollableScrollPhysics(),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _SkelBox(height: 240, radius: 0), // hero
                    Padding(
                      padding: EdgeInsets.all(20),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _SkelBox(
                                height: 230,
                                radius: AppRadii.lg), // хөвөгч info card
                            SizedBox(height: 28),
                            _SkelBox(width: 140, height: 12, radius: 6),
                            SizedBox(height: 12),
                            _SkelBox(height: 84, radius: AppRadii.lg),
                            SizedBox(height: 10),
                            _SkelBox(height: 84, radius: AppRadii.lg),
                          ]),
                    ),
                  ]),
            ),
          ),
          // left only (no right: 0): a tight width would centre the button.
          Positioned(
              top: 0,
              left: 0,
              child: SafeArea(
                  bottom: false,
                  child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                      child: GlassIconButton(
                          icon: AppIcons.back,
                          onMedia: true,
                          tooltip: tr('Буцах'),
                          onTap: _goBack)))),
        ]),
      );

  // ── Алдаа / олдсонгүй байдал — чимээгүй хоосон дэлгэцийн оронд ──
  Widget _problemView() => Scaffold(
        backgroundColor: AppColors.bgBase,
        // Зөвхөн буцах товчтой толгой (DS-06)
        appBar: const AppHeader.title(
            title: '', fallbackLocation: AppRoutes.explore),
        body: SafeArea(
            child: Center(
                child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(
                _notFound
                    ? Icons.location_off_outlined
                    : Icons.wifi_off_outlined,
                color: AppColors.textTertiary,
                size: 48),
            const SizedBox(height: 16),
            Text(_notFound ? tr('Газар олдсонгүй') : tr('Ачаалж чадсангүй'),
                style: AppTextStyles.h2),
            const SizedBox(height: 8),
            Text(
                _notFound
                    ? tr('Энэ газар устсан эсвэл холбоос хуучирсан байна')
                    : tr('Сүлжээгээ шалгаад дахин оролдоно уу'),
                textAlign: TextAlign.center,
                style: AppTextStyles.bodyMd
                    .copyWith(color: AppColors.textSecondary)),
            const SizedBox(height: 20),
            // Хуудасны primary (DS-03): бусад алдааны төлөвтэй ижил md pill.
            if (_notFound)
              GradientButton(
                  label: tr('Буцах'),
                  size: GradientButtonSize.md,
                  fullWidth: false,
                  onPressed: _goBack)
            else
              GradientButton(
                  label: tr('Дахин оролдох'),
                  size: GradientButtonSize.md,
                  fullWidth: false,
                  onPressed: _load),
          ]),
        ))),
      );

  // Зураггүй газрын нүүр — emoji биш, газрын төрлийн icon (DS-09)
  Widget _coverFallback(String? type) => Container(
      decoration: const BoxDecoration(gradient: AppColors.accentGradient),
      child: Center(
          child: Icon(AppIcons.venueType(type),
              size: 72, color: Colors.white.withValues(alpha: 0.9))));

  // Check-in (DS-03): ирээгүй үед primary GradientButton, ирсэн үед secondary
  // OutlineButton — lime icon нь "та энд байна" төлвийг хадгална.
  // Хоёулаа бүтэн өргөнтэй 52px pill; "Үнэлгээ" товч доор нь тусдаа мөрөнд
  // байрлана, учир нь хагас өргөнд "Та энд байна · Гарах" шошго тасардаг.
  Widget _checkInButton(bool checkedIn) => checkedIn
      ? OutlineButton(
          label: tr('Та энд байна · Гарах'),
          icon: _checkinBusy
              ? const SizedBox.square(
                  dimension: 18, child: OwlLoading(size: 18, compact: true))
              : Icon(Icons.where_to_vote, size: 20, color: AppColors.lime),
          onPressed: _checkinBusy ? null : _toggleCheckIn)
      : GradientButton(
          label: tr('Энд ирснээ тэмдэглэх'),
          icon: const Icon(Icons.where_to_vote_outlined, size: 20),
          busy: _checkinBusy,
          onPressed: _toggleCheckIn);

  Widget _eventTile(Map<String, dynamic> e) {
    final starts = DateTime.tryParse(e['starts_at'] as String? ?? '');
    final clock = starts == null ? null : eventClock(starts);
    final dateStr = clock == null
        ? ''
        : tr('{0}-р сарын {1}, {2}:{3}', [
            clock.month,
            clock.day,
            clock.hour.toString().padLeft(2, '0'),
            clock.minute.toString().padLeft(2, '0'),
          ]);
    final price = e['price'] as int? ?? 0;
    return _Tap(
      onTap: () => showEventDetailSheet(
          context,
          EventItem(
            id: e['id'] as String,
            organizerId: e['organizer_id'] as String?,
            moderationStatus: e['moderation_status'] as String? ?? 'approved',
            title: e['title'] as String? ?? 'Event',
            description:
                e['description'] as String?, // sheet дээр тайлбар харагдана
            coverUrl: e['cover_url'] as String?,
            startsAt: starts ?? DateTime.now(),
            price: price,
            venueName: _venue?['name'] as String?,
          )),
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        // Шилэн эвент карт — glass давхарга + hairline
        decoration: BoxDecoration(
            color: AppColors.bgSurface,
            borderRadius: AppRadii.lgR),
        child: Row(children: [
          ClipRRect(
              borderRadius: const BorderRadius.horizontal(
                  left: Radius.circular(AppRadii.lg)),
              child: SizedBox(
                  width: 74,
                  height: 74,
                  child: e['cover_url'] != null
                      ? AuthorizedImage(
                          imageUrl: e['cover_url'] as String,
                          fit: BoxFit.cover,
                          memCacheWidth: 360,
                          errorWidget: (_, __, ___) => _evPlaceholder())
                      : _evPlaceholder())),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                Text(e['title'] as String? ?? 'Event',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.labelMd
                        .copyWith(color: AppColors.textPrimary)),
                const SizedBox(height: 3),
                Text(dateStr,
                    style: AppTextStyles.bodyXs
                        .copyWith(color: AppColors.accentText)),
              ])),
          Padding(
              padding: const EdgeInsets.only(right: 14),
              child: Text(price == 0 ? tr('Үнэгүй') : _fmtPrice(price),
                  style: AppTextStyles.bodyXs.copyWith(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w700))),
        ]),
      ),
    );
  }

  // Эвентийн зураггүй үеийн орлуулагч — emoji биш, Material icon
  Widget _evPlaceholder() => Container(
      decoration: const BoxDecoration(gradient: AppColors.accentGradient),
      child: const Center(
          child:
              Icon(Icons.celebration_rounded, color: Colors.white, size: 26)));
}

// ─── Review preview карт — АМЬДРАЛ section ───
class _ReviewCard extends StatelessWidget {
  final PlaceReview review;
  const _ReviewCard({required this.review});
  @override
  Widget build(BuildContext context) {
    final username = (review.username ?? tr('Хэрэглэгч')).replaceAll('@', '');
    final mine = review.userId == SupabaseService.currentUser?.id;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: AppColors.bgSurface,
          borderRadius: AppRadii.lgR),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          AppAvatar(
              imageUrl: review.avatarUrl,
              initial: username.isNotEmpty ? username[0].toUpperCase() : '?',
              size: 32),
          const SizedBox(width: 8),
          Expanded(
              child: Text('@$username',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.labelMd
                      .copyWith(color: AppColors.textPrimary))),
          _starsRow(review.rating),
          if (!mine)
            IconButton(
                tooltip: tr('Үнэлгээг мэдээлэх'),
                onPressed: () => showReportSheet(context,
                    targetType: 'review', targetId: review.id),
                icon: const Icon(Icons.flag_outlined, size: 18)),
        ]),
        if (mine) ContentReviewNotice(status: review.moderationStatus),
        if (review.comment.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(review.comment,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodySm
                  .copyWith(color: AppColors.textPrimary, height: 1.4)),
        ],
      ]),
    );
  }
}

// ─── Дарлт мэдрэмж — scale + hover курсор (веб) ───
class _Tap extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final HitTestBehavior behavior;
  const _Tap(
      {required this.child,
      this.onTap,
      this.behavior = HitTestBehavior.deferToChild});
  @override
  State<_Tap> createState() => _TapState();
}

class _TapState extends State<_Tap> {
  bool _down = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor:
            widget.onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
        child: GestureDetector(
          behavior: widget.behavior,
          onTap: widget.onTap,
          onTapDown: (_) => setState(() => _down = true),
          onTapUp: (_) => setState(() => _down = false),
          onTapCancel: () => setState(() => _down = false),
          child: AnimatedScale(
            scale: _down ? 0.96 : 1.0,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            child: widget.child,
          ),
        ),
      );
}

// ─── Зөөлөн цохилдог skeleton хайрцаг ───
// The shared pulse: the same rhythm as every other loading page, and still
// for someone who turned motion off.
class _SkelBox extends StatelessWidget {
  final double? width, height;
  final double radius;
  const _SkelBox({this.width, this.height, this.radius = 12});

  @override
  Widget build(BuildContext context) => SkeletonPulse(
        child: Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
              color: AppColors.bgSurface,
              borderRadius: BorderRadius.circular(radius)),
        ),
      );
}
