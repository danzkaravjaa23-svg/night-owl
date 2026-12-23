import '../../../core/widgets/content_review_notice.dart';
import '../../profile/widgets/block_report_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../providers/event_provider.dart';
import '../../auth/providers/auth_provider.dart';
import '../../post/services/content_publication.dart';

const _kMonths = [
  '',
  '1-р сар',
  '2-р сар',
  '3-р сар',
  '4-р сар',
  '5-р сар',
  '6-р сар',
  '7-р сар',
  '8-р сар',
  '9-р сар',
  '10-р сар',
  '11-р сар',
  '12-р сар'
];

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

// Товч тоо: 1200 → 1.2k
String _fmtCount(int n) => n >= 1000 ? '${(n / 100).round() / 10}k' : '$n';

/// Постерын өргөн — хажуугийн 20 padding-аас гадна 34 үлдээж дараагийн карт
/// ирмэгээрээ "цухуйна" (rail гүйдэг нь харагдана), веб өргөн цонхонд clamp
double _posterWidth(BuildContext context) =>
    (MediaQuery.of(context).size.width - 40 - 34).clamp(240.0, 540.0);

class EventsRail extends ConsumerWidget {
  const EventsRail({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final eventsAsync = ref.watch(upcomingEventsProvider);
    // Ачаалж байхад skeleton — feed доош "үсрэхгүй", байрлалаа урьдчилж эзэлнэ
    if (eventsAsync.isLoading && !eventsAsync.hasValue) {
      return const _RailSkeleton();
    }
    if (eventsAsync.hasError) {
      return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Row(children: [
            const Expanded(child: Text('Эвентүүдийг ачаалж чадсангүй.')),
            TextButton(
                onPressed: () => ref.invalidate(upcomingEventsProvider),
                child: const Text('Дахин оролдох')),
          ]));
    }
    final events = eventsAsync.valueOrNull ?? [];
    if (events.isEmpty) return const SizedBox.shrink();

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      // Секцийн гарчиг — нэгдсэн sectionLabel хэв маяг
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
        child:
            Text('УДАХГҮЙ БОЛОХ ЭВЕНТҮҮД', style: AppTextStyles.sectionLabel),
      ),
      // Бүтэн өргөн постер картууд — хэвтээ swipe
      SizedBox(
        height: 200,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          itemCount: events.length,
          separatorBuilder: (_, __) => const SizedBox(width: 14),
          itemBuilder: (_, i) => _EventCard(event: events[i]),
        ),
      ),
      const SizedBox(height: 14),
    ]);
  }
}

/// Shared poster and real RSVP details for curated and regular event lists.
class EventPosterCard extends StatelessWidget {
  final EventItem event;
  const EventPosterCard({super.key, required this.event});

  @override
  Widget build(BuildContext context) => _EventCard(event: event);
}

// ─── Ачаалж байх үеийн skeleton мөр (постер хэмжээтэй) ───
class _RailSkeleton extends StatelessWidget {
  const _RailSkeleton();
  @override
  Widget build(BuildContext context) {
    final w = _posterWidth(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Padding(
          padding: EdgeInsets.fromLTRB(20, 24, 20, 12),
          child: _SkelBox(width: 180, height: 12, radius: 6)),
      SizedBox(
        height: 200,
        child: ListView(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 20),
            children: [
              _SkelBox(width: w, height: 200, radius: AppRadii.lg),
              const SizedBox(width: 14),
              _SkelBox(width: w, height: 200, radius: AppRadii.lg),
            ]),
      ),
      const SizedBox(height: 14),
    ]);
  }
}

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

// ─── Дарлт мэдрэмж — scale + hover курсор (веб) ───
class _Tap extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  const _Tap({required this.child, this.onTap});
  @override
  State<_Tap> createState() => _TapState();
}

class _TapState extends State<_Tap> {
  bool _down = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor:
            widget.onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
        // A screen reader says "button" for a poster or an answer that can
        // be tapped, and "dimmed" for one that cannot yet.
        child: Semantics(
          button: true,
          enabled: widget.onTap != null,
          child: GestureDetector(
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
        ),
      );
}

/// Гарын үсэг болсон nightlife постер карт:
/// бүтэн зураг (200 өндөр, радиус 24) + 3 шатлалт scrim,
/// зүүн дээд ШИЛЭН ОГНООНЫ chip (өдөр том / сар micro),
/// баруун дээд үнийн pill, зүүн доод гарчиг+газар, баруун доод RSVP stack.
class _EventCard extends StatelessWidget {
  final EventItem event;
  const _EventCard({required this.event});

  void _showDetail(BuildContext context) =>
      showEventDetailSheet(context, event);

  static String _dateStr(DateTime d) {
    final l = d.toLocal();
    final h = l.hour.toString().padLeft(2, '0');
    final m = l.minute.toString().padLeft(2, '0');
    return '${l.day} ${_kMonths[l.month]}, $h:$m';
  }

  static String _timeStr(DateTime d) {
    final l = d.toLocal();
    return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final d = event.startsAt.toLocal();
    return _Tap(
      onTap: () => _showDetail(context),
      child: Container(
        width: _posterWidth(context),
        // Хүрээгүй постер + гүн сүүдэр (карт агаарт хөвөх мэдрэмж)
        decoration: BoxDecoration(
          borderRadius: AppRadii.lgR,
          boxShadow: AppColors.shadowCard,
        ),
        child: ClipRRect(
          borderRadius: AppRadii.lgR,
          child: Stack(fit: StackFit.expand, children: [
            // ── Бүтэн зураг (full-bleed постер) ──
            event.coverUrl != null
                ? AuthorizedImage(
                    imageUrl: event.coverUrl!,
                    fit: BoxFit.cover,
                    memCacheWidth: 1000, // постер хэмжээний decode
                    fadeInDuration: const Duration(milliseconds: 180),
                    placeholder: (_, __) => _coverPlaceholder(),
                    errorWidget: (_, __, ___) => _coverPlaceholder())
                : _coverPlaceholder(),

            // ── 3 шатлалт scrim — доод текст уншигдахуйц ──
            const DecoratedBox(
                decoration: BoxDecoration(
                    gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                  Colors.transparent,
                  Color(0x59000000),
                  Color(0xE8000000),
                ],
                        stops: [
                  0.35,
                  0.62,
                  1.0
                ]))),

            // ── Огнооны chip — зүүн дээд (өдөр том / сар micro, шилэн) ──
            Positioned(
                top: 12,
                left: 12,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.45),
                    borderRadius: AppRadii.mdR,
                    // Зурган дээрх шилэн chip — горимоос үл хамааран харанхуй хэв
                  ),
                  // Огноо — токен хэмжээс (өмнө нь сарын шошго 8px, уншигдахгүй байв)
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(d.day.toString().padLeft(2, '0'),
                        style: AppTextStyles.h2.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            height: 1.05)),
                    Text('${d.month}-Р САР',
                        style: AppTextStyles.bodyXs.copyWith(
                            color: Colors.white70,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.1)),
                  ]),
                )),

            // ── Үнийн pill — баруун дээд (шилэн) ──
            Positioned(
                top: 12,
                right: 12,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                  decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.45),
                      borderRadius: AppRadii.pillR),
                  child: Text(
                      event.price == 0 ? 'Үнэгүй' : _fmtPrice(event.price),
                      style: AppTextStyles.labelSm.copyWith(
                          color: event.price == 0
                              ? AppColors.limeDark
                              : Colors.white,
                          letterSpacing: 0,
                          fontWeight: FontWeight.w800)),
                )),

            // ── Доод контент: гарчиг+газар (зүүн) / RSVP stack (баруун) ──
            Positioned(
                left: 14,
                right: 14,
                bottom: 13,
                child:
                    Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                        Text(event.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyles.labelLg.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                height: 1.15,
                                shadows: const [
                                  Shadow(blurRadius: 8, color: Colors.black87)
                                ])),
                        const SizedBox(height: 5),
                        Row(children: [
                          const Icon(AppIcons.venue,
                              size: 12, color: Colors.white70),
                          const SizedBox(width: 3),
                          Flexible(
                              child: Text(event.venueName ?? '—',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyles.labelSm.copyWith(
                                      color: Colors.white70,
                                      letterSpacing: 0.3,
                                      shadows: const [
                                        Shadow(
                                            blurRadius: 6,
                                            color: Colors.black87)
                                      ]))),
                          const SizedBox(width: 8),
                          const Icon(Icons.schedule,
                              size: 12, color: Colors.white70),
                          const SizedBox(width: 3),
                          Text(_timeStr(event.startsAt),
                              style: AppTextStyles.labelSm.copyWith(
                                  color: Colors.white70,
                                  letterSpacing: 0.3,
                                  shadows: const [
                                    Shadow(blurRadius: 6, color: Colors.black87)
                                  ])),
                        ]),
                      ])),
                  // Бодит RSVP тоо — цөөхөн үед огт харуулахгүй (хуурамч hype байхгүй)
                  if (event.attendeeCount >= 5) ...[
                    const SizedBox(width: 10),
                    _AttendeeStack(count: event.attendeeCount),
                  ],
                ])),
          ]),
        ),
      ),
    );
  }

  // Зураггүй эвентийн орлуулагч — emoji биш, Material icon
  Widget _coverPlaceholder() => Container(
      decoration: const BoxDecoration(gradient: AppColors.accentGradient),
      child: const Center(
          child:
              Icon(Icons.celebration_rounded, color: Colors.white, size: 36)));
}

/// Оролцогчдын stack — 3 давхарласан 24px дүрс (-8 offset) + "+N" шилэн pill.
/// Provider-т аватар URL байхгүй тул дүрсүүд нь ерөнхий silhouette,
/// тоо нь бодит attendee_count (>=5 үед л харагдана).
class _AttendeeStack extends StatelessWidget {
  final int count;
  const _AttendeeStack({required this.count});

  static const _tints = [
    AppColors.accentPurple,
    AppColors.magenta,
    AppColors.steel
  ];

  @override
  Widget build(BuildContext context) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
            width: 24 + 2 * 16,
            height: 24,
            child: Stack(children: [
              for (var i = 0; i < 3; i++)
                Positioned(
                    left: i * 16.0,
                    child: Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _tints[i].withValues(alpha: 0.85),
                          border: Border.all(
                              color: const Color(0xE6050505), width: 2)),
                      child: const Icon(Icons.person,
                          size: 12, color: Colors.white70),
                    )),
            ])),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.5),
              borderRadius: AppRadii.pillR),
          child: Text('+${_fmtCount(count)}',
              style: AppTextStyles.labelSm.copyWith(
                  color: Colors.white,
                  letterSpacing: 0,
                  fontWeight: FontWeight.w800)),
        ),
      ]);
}

/// Event detail-ийг RSVP-тэй sheet-ээр нээх (feed rail + venue detail-аас дуудна)
void showEventDetailSheet(BuildContext context, EventItem event) {
  // Урт тайлбартай эвент overflow хийхгүй — өндөр нь дотроо scroll-тай.
  // Өнгө, радиус, бариулыг bottomSheetTheme (showDragHandle) өгнө. Root
  // navigator дээр нээгддэг тул snackbar sheet-ийн ДООР гарна — алдааг
  // sheet дотор харуулна.
  showAppSheet<void>(
    context: context,
    builder: (_) => _EventDetailSheet(event: event),
  );
}

// ─── Event detail + RSVP (Очно / Сонирхож байна) ───
class _EventDetailSheet extends ConsumerStatefulWidget {
  final EventItem event;
  const _EventDetailSheet({required this.event});
  @override
  ConsumerState<_EventDetailSheet> createState() => _EventDetailSheetState();
}

class _EventDetailSheetState extends ConsumerState<_EventDetailSheet> {
  bool _busy = false;
  int _ticket = 0;

  /// RSVP-ийн алдаа. Sheet root navigator дээр байх тул SnackBar түүний
  /// ДООР зурагдана — үйлдлийн дэргэд энд харуулж, дахин оролдоход цэвэрлэнэ.
  String? _error;

  Future<void> _toggle(String status) async {
    final value = ref.read(eventRsvpProvider(widget.event.id));
    if (_busy || value.isLoading || value.hasError || !value.hasValue) return;
    if (ref.read(sessionUserIdProvider) == null) {
      setState(() => _error = 'Нэвтэрнэ үү');
      return;
    }
    final service = ref.read(eventServiceProvider);
    final session = service.captureSession();
    final ticket = ++_ticket;
    // The same light tick as a vote in a poll.
    HapticFeedback.selectionClick();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await service.setRsvp(session, widget.event.id,
          value.requireValue.mine == status ? null : status);
      if (!mounted || ticket != _ticket) return;
      session.check();
      ref.invalidate(upcomingEventsProvider);
    } catch (error) {
      if (!mounted || ticket != _ticket) return;
      setState(() => _error = error is PublicationFailure
          ? error.message
          : 'Оролцооны өөрчлөлтийг баталж чадсангүй. Дахин шалгана уу.');
    } finally {
      session.close();
      if (mounted && ticket == _ticket) {
        // A failed response may still have committed. Reload before another toggle.
        ref.invalidate(eventRsvpProvider(widget.event.id));
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(sessionUserIdProvider, (previous, next) {
      if (previous != next) {
        setState(() {
          _ticket++;
          _busy = false;
          _error = null;
        });
      }
    });
    final state = ref.watch(eventRsvpProvider(widget.event.id));
    final current = state.valueOrNull;
    final ready = !state.isLoading && !state.hasError && current != null;
    final disabled = !ready || _busy;
    final e = widget.event;
    // A place without a name is hidden from this person: nothing to open.
    final venueId = e.venueName == null
        ? null
        : ref.watch(eventVenueProvider(e.id)).valueOrNull;
    // SafeArea-ийн доод зайг (док/nav bar) хасна — урт sheet дэлгэцийн оройд тулахгүй
    final maxH = (MediaQuery.of(context).size.height * 0.85 -
            MediaQuery.paddingOf(context).bottom)
        .clamp(0.0, double.infinity);
    return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── Scroll болох хэсэг (урт тайлбар) — RSVP мөр доор нь тогтмол ──
                  Flexible(
                      child: SingleChildScrollView(
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(e.title, style: AppTextStyles.h2),
                          if (e.organizerId == ref.read(sessionUserIdProvider))
                            ContentReviewNotice(status: e.moderationStatus),
                          TextButton.icon(
                              onPressed: () => showReportSheet(context,
                                  targetType: 'event', targetId: e.id),
                              icon: const Icon(Icons.flag_outlined, size: 18),
                              label: const Text('Эвентийн агуулгыг мэдээлэх')),
                          const SizedBox(height: 8),
                          _line(AppIcons.venue, e.venueName ?? '—',
                              onTap: venueId == null
                                  ? null
                                  : () {
                                      Navigator.of(context).pop();
                                      context.push('/place/$venueId');
                                    }),
                          _line(
                              Icons.schedule, _EventCard._dateStr(e.startsAt)),
                          _line(
                              Icons.confirmation_num_outlined,
                              e.price == 0
                                  ? 'Газарт орох: үнэгүй'
                                  : 'Газарт орох: ${_fmtPrice(e.price)}'),
                          const SizedBox(height: 8),
                          Text(
                              'Очно / Сонирхож байна нь тасалбар биш. Орох нөхцөлийг зохион байгуулагчаас лавлана уу.',
                              style: AppTextStyles.bodyXs.copyWith(
                                  color: AppColors.textSecondary, height: 1.5)),
                          if (e.description?.isNotEmpty == true) ...[
                            const SizedBox(height: 12),
                            Text(e.description!,
                                style: AppTextStyles.bodyMd.copyWith(
                                    color: AppColors.textSecondary,
                                    height: 1.4)),
                          ],
                        ]),
                  )),
                  const SizedBox(height: 16),

                  // ── RSVP товчнууд ──
                  Row(children: [
                    Expanded(
                        child: _rsvpBtn(
                            label: 'Очно',
                            count: ready ? current.going : 0,
                            active: ready && current.mine == 'going',
                            disabled: disabled,
                            icon: Icons.check_circle,
                            color: AppColors.success,
                            onTap: () => _toggle('going'))),
                    const SizedBox(width: 10),
                    Expanded(
                        child: _rsvpBtn(
                            label: 'Сонирхож байна',
                            count: ready ? current.interested : 0,
                            active: ready && current.mine == 'interested',
                            disabled: disabled,
                            icon: Icons.star,
                            // Текст/icon/хүрээнд — accentText (DS-01)
                            color: AppColors.accentText,
                            onTap: () => _toggle('interested'))),
                  ]),
                  const SizedBox(height: 8),
                  if (_error != null)
                    Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Semantics(
                            liveRegion: true,
                            child: Text(_error!,
                                style: AppTextStyles.bodyXs
                                    .copyWith(color: AppColors.danger)))),
                  if (ready)
                    Text(
                        '${current.going} очно · ${current.interested} сонирхож байна',
                        style: AppTextStyles.bodyXs
                            .copyWith(color: AppColors.textTertiary)),
                  if (_busy || state.isLoading)
                    const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text('Оролцооны төлөвийг шалгаж байна…')),
                  if (state.hasError) ...[
                    const Text('Оролцооны мэдээллийг ачаалж чадсангүй.'),
                    TextButton(
                        onPressed: () =>
                            ref.invalidate(eventRsvpProvider(e.id)),
                        child: const Text('Дахин оролдох')),
                  ],
                ]),
          ),
        ));
  }

  Widget _rsvpBtn({
    required String label,
    required int count,
    required bool active,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
    required bool disabled,
  }) =>
      _Tap(
        // Ачаалж дуустал идэвхгүй — stale optimistic race-ээс сэргийлнэ
        onTap: disabled ? null : onTap,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 150),
          opacity: disabled ? 0.5 : 1,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              color:
                  active ? color.withValues(alpha: 0.18) : AppColors.bgSurface,
              borderRadius: AppRadii.mdR,
              // The outline shows the chosen answer only.
              border: Border.all(
                  color: active ? color : Colors.transparent, width: 1.5),
            ),
            child: Column(children: [
              Icon(icon,
                  color: active ? color : AppColors.textSecondary, size: 20),
              const SizedBox(height: 4),
              Text('$label${count > 0 ? '  ·  $count' : ''}',
                  textAlign: TextAlign.center,
                  style: AppTextStyles.bodyXs.copyWith(
                      color: active ? color : AppColors.textPrimary,
                      fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      );

  Widget _line(IconData i, String t, {VoidCallback? onTap}) {
    final row = Row(children: [
      Icon(i, size: 16, color: AppColors.accentText),
      const SizedBox(width: 8),
      Expanded(
          child: Text(t,
              style: AppTextStyles.bodyMd.copyWith(
                  color: onTap == null
                      ? AppColors.textPrimary
                      : AppColors.accentText))),
      if (onTap != null)
        Icon(AppIcons.forward, size: 18, color: AppColors.accentText),
    ]);
    if (onTap == null) {
      return Padding(padding: const EdgeInsets.only(bottom: 6), child: row);
    }
    return Semantics(
        button: true,
        child: InkWell(
            key: const ValueKey('event-place'),
            onTap: onTap,
            borderRadius: AppRadii.mdR,
            child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44), child: row)));
  }
}
