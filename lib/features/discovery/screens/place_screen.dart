import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../models/venue.dart';
import '../services/discovery_service.dart';
import 'discovery_screen.dart';
import '../../feathers/screens/feathers_screen.dart' show PartnerPlaceCard;
import '../../profile/utils/app_links.dart';
import '../../../core/share/share_sheet.dart';
import '../../auth/providers/auth_provider.dart';
import '../../map/providers/venue_bookmarks_provider.dart';
import '../../map/providers/venue_provider.dart';
import '../../map/widgets/place_reviews_sheet.dart';
import '../../map/widgets/venue_information_sheet.dart'
    show openHoursInWords, venuePhoneUrl, venueRecordedHours;
import '../../map/widgets/venue_operating_review.dart';
import '../../../core/widgets/post_grid_thumbnail.dart';
import '../../../core/l10n/tr.dart';

class PlaceScreen extends ConsumerStatefulWidget {
  final String venueRef;
  const PlaceScreen({super.key, required this.venueRef});
  @override
  ConsumerState<PlaceScreen> createState() => _PlaceScreenState();
}

class _PlaceScreenState extends ConsumerState<PlaceScreen> {
  DiscoveryService get _service => ref.read(discoveryServiceProvider);
  late Future<(JsonRow?, List<JsonRow>)> _data;
  late (String?, String, int) _requestKey;
  bool _busy = false;

  /// Only the place's other ids arrived: what is shown stays meanwhile.
  bool _stay = false;
  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    final refs = ref.read(placeRefsProvider(widget.venueRef));
    _requestKey = (
      ref.read(sessionUserIdProvider),
      refs.join(' '),
      ref.read(socialVersionProvider)
    );
    _data = () async {
      final result = await Future.wait<dynamic>([
        _service.venue(widget.venueRef),
        _service.venuePosts(refs),
      ]);
      final venue = result[0] as JsonRow?;
      // Хуваалцах цонхны гарчигт.
      _placeName = venue?['name'] as String?;
      return (
        venue,
        result[1] as List<JsonRow>,
      );
    }();
  }

  Future<void> _open(Uri uri, {bool directions = false}) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        if (directions) {
          unawaited(_service.activity('directions', target: widget.venueRef));
        }
      } else {
        throw StateError('open');
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(tr('Холбоос нээж чадсангүй'))));
      }
    }
  }

  // Хуваалцах цонх: Messenger, Facebook, Instagram, Telegram г.м. руу шууд.
  // Ачаалсан нэр байвал гарчигт орно; хүлээхгүйгээр шууд нээгдэнэ.
  String? _placeName;
  bool _sharing = false;

  Future<void> _share() async {
    if (_sharing) return;
    _sharing = true;
    try {
      await showShareSheet(
          context,
          ShareContent(
              url: placeLink(widget.venueRef),
              title: placeShareTitle(_placeName)),
          chatMessage: placeChatMessage(widget.venueRef));
    } finally {
      _sharing = false;
    }
  }

  Future<void> _directions(JsonRow venue) => _open(
      Uri.https('www.google.com', '/maps/dir/', {
        'api': '1',
        'destination': venue['lat'] != null && venue['lng'] != null
            ? '${venue['lat']},${venue['lng']}'
            : tr('{0}, Улаанбаатар', [venue['name']])
      }),
      directions: true);

  /// Saves or unsaves the place; [retry] re-reads a failed bookmark list.
  Future<void> _toggleSaved({required bool retry}) async {
    if (_service.me == null) {
      context.push(
          '/auth?next=${Uri.encodeComponent('/place/${widget.venueRef}')}');
      return;
    }
    if (retry) {
      ref.invalidate(venueBookmarksProvider);
      return;
    }
    // Felt under the finger, like saving a post in the feed.
    HapticFeedback.lightImpact();
    setState(() => _busy = true);
    try {
      await ref.read(venueBookmarksProvider.notifier).toggle(widget.venueRef,
          aliases: ref.read(placeRefsProvider(widget.venueRef)));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(discoveryError(e))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _sourceLink(String label, Uri uri) => TextButton(
      onPressed: () => _open(uri),
      style: TextButton.styleFrom(
          foregroundColor: AppColors.textSecondary,
          textStyle: AppTextStyles.caption,
          padding: const EdgeInsets.only(right: AppSpacing.x3)),
      child: Text(label));

  @override
  Widget build(BuildContext context) {
    final refs = ref.watch(placeRefsProvider(widget.venueRef));
    final requestKey = (
      ref.watch(sessionUserIdProvider),
      refs.join(' '),
      ref.watch(socialVersionProvider)
    );
    if (requestKey != _requestKey) {
      _stay = requestKey.$1 == _requestKey.$1 &&
          requestKey.$3 == _requestKey.$3 &&
          requestKey.$2.startsWith(_requestKey.$2);
      _reload();
    }
    final bookmarks = ref.watch(venueBookmarksProvider);
    final saved = bookmarks.valueOrNull?.any(refs.contains) ?? false;
    return Scaffold(
        appBar: AppHeader.title(
            title: tr('Газрын мэдээлэл'),
            compact: true,
            fallbackLocation: '/discovery',
            actions: [
              GlassIconButton(
                  icon: AppIcons.share,
                  tooltip: tr('Хуваалцах'),
                  onTap: _share)
            ]),
        body: FutureBuilder<(JsonRow?, List<JsonRow>)>(
            future: _data,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return DiscoveryProblem(
                    error: snapshot.error!, retry: () => setState(_reload));
              }
              if (!snapshot.hasData ||
                  (snapshot.connectionState != ConnectionState.done &&
                      !_stay)) {
                return const Center(child: OwlLoading());
              }
              final (venue, posts) = snapshot.data!;
              if (venue == null) {
                return EmptyState(
                    icon: AppIcons.venue, title: tr('Газар олдсонгүй'));
              }
              final owned = venue['venues'] as JsonRow?;
              final about = (owned?['description'] as String? ?? '').trim();
              final sourceHours = venue['hours'] as String?;
              final hours = sourceHours != null
                  ? openHoursInWords(sourceHours)
                  : venueRecordedHours(
                      Venue.fromJson({'id': widget.venueRef, ...?owned}));
              final phone = venuePhoneUrl(venue['phone'] as String?);
              return RefreshIndicator(
                  onRefresh: () async {
                    if (_busy) return;
                    setState(_reload);
                    ref.invalidate(venueBookmarksProvider);
                    try {
                      await _data;
                    } catch (_) {
                      // FutureBuilder displays the error and its retry action.
                    }
                  },
                  child: ListView(
                      padding: EdgeInsets.only(
                          bottom: AppSpacing.x6 +
                              MediaQuery.paddingOf(context).bottom),
                      children: [
                        if (venue['cover_url'] != null)
                          AspectRatio(
                              aspectRatio: 16 / 10,
                              child: AuthorizedImage(
                                  imageUrl: venue['cover_url'] as String,
                                  fit: BoxFit.cover,
                                  memCacheWidth: 1440)),
                        Padding(
                            padding: const EdgeInsets.all(AppSpacing.page),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(venue['name'] as String,
                                      style: AppTextStyles.h1),
                                  const SizedBox(height: AppSpacing.x2),
                                  Text(
                                      venue['address'] as String? ??
                                          tr('Хаяг нэмэгдээгүй'),
                                      style: AppTextStyles.bodyMd.copyWith(
                                          color: AppColors.textSecondary)),
                                  if (about.isNotEmpty) ...[
                                    const SizedBox(height: AppSpacing.x3),
                                    Text(about, style: AppTextStyles.bodyMd),
                                  ],
                                  if (hours != null)
                                    ListTile(
                                        contentPadding: EdgeInsets.zero,
                                        leading: const Icon(Icons.schedule),
                                        title: Text(hours),
                                        subtitle: Text(venue['source_label'] ==
                                                'OpenStreetMap'
                                            ? tr('OpenStreetMap-д бүртгэсэн цаг')
                                            : tr('Бүртгэсэн ажиллах цаг'))),
                                  const SizedBox(height: AppSpacing.x3),
                                  // A place its owner registered here is
                                  // not only a point on somebody's map.
                                  if (venue['venue_id'] == null)
                                  VenueOperatingReview(
                                    venueRefs: [
                                      ...refs,
                                      if (venue['source_url'] is String)
                                        venue['source_url'] as String
                                    ],
                                  ),
                                  if (venue['price_min'] != null)
                                    ListTile(
                                        contentPadding: EdgeInsets.zero,
                                        leading:
                                            const Icon(Icons.payments_outlined),
                                        title: Text(
                                            '${venue['price_min']}–${venue['price_max'] ?? venue['price_min']} ₮')),
                                  Wrap(
                                      spacing: AppSpacing.x2,
                                      runSpacing: AppSpacing.x2,
                                      children: [
                                        for (final vibe
                                            in (venue['vibes'] as List? ?? []))
                                          Chip(label: Text(tr('$vibe')))
                                      ]),
                                  PartnerPlaceCard(venueRef: widget.venueRef),
                                  const SizedBox(height: AppSpacing.x4),
                                  GradientButton(
                                      icon:
                                          const Icon(Icons.directions_outlined),
                                      label: tr('Чиглэл авах'),
                                      onPressed: () => _directions(venue)),
                                  const SizedBox(height: AppSpacing.x2),
                                  Row(children: [
                                    _PlaceAction(
                                        icon: bookmarks.hasError
                                            ? Icons.refresh_rounded
                                            : saved
                                                ? AppIcons.saveActive
                                                : AppIcons.save,
                                        label: bookmarks.hasError
                                            ? tr('Дахин шалгах')
                                            : saved
                                                ? tr('Хадгалсан')
                                                : tr('Хадгалах'),
                                        onTap: _busy || bookmarks.isLoading
                                            ? null
                                            : () => _toggleSaved(
                                                retry: bookmarks.hasError)),
                                    if (phone != null)
                                      _PlaceAction(
                                          icon: Icons.call_outlined,
                                          label: tr('Залгах'),
                                          onTap: () => _open(phone)),
                                    if (venue['menu_url'] != null)
                                      _PlaceAction(
                                          icon: Icons.restaurant_menu,
                                          label: tr('Меню'),
                                          onTap: () => _open(Uri.parse(
                                              venue['menu_url'] as String))),
                                    if (venue['venue_id'] != null)
                                      _PlaceAction(
                                          icon: Icons.star_outline_rounded,
                                          label: tr('Үнэлгээ'),
                                          onTap: () => context.push(
                                              '/venue/reviews/${venue['venue_id']}'))
                                    else if (widget.venueRef.startsWith('osm:'))
                                      _PlaceAction(
                                          icon: Icons.star_outline_rounded,
                                          label: tr('Сэтгэгдэл##Reviews'),
                                          onTap: () => showPlaceReviews(context,
                                              place: (id: widget.venueRef),
                                              name: venue['name'] as String)),
                                  ]),
                                  if (venue['reviewed_at'] != null)
                                    ListTile(
                                        contentPadding: EdgeInsets.zero,
                                        leading: const Icon(
                                            Icons.fact_check_outlined),
                                        title: Text(
                                            tr('Бүртгэлийн мэдээллийг хянасан')),
                                        subtitle: Text('${venue['reviewed_at']}'
                                            .split('T')
                                            .first)),
                                  // The map's licence asks for the names; they
                                  // need no more room than a caption.
                                  if (venue['source_url'] != null ||
                                      venue['source_label'] == 'OpenStreetMap')
                                    Wrap(children: [
                                      if (venue['source_url'] != null)
                                        _sourceLink(
                                            tr('Эх сурвалж: {0}', [venue['source_label'] ?? tr('холбоос')]),
                                            Uri.parse(
                                                venue['source_url'] as String)),
                                      if (venue['source_label'] ==
                                          'OpenStreetMap')
                                        _sourceLink(
                                            '© OpenStreetMap contributors · ODbL',
                                            Uri.https('www.openstreetmap.org',
                                                '/copyright')),
                                    ]),
                                  const SizedBox(height: AppSpacing.page),
                                  Text(tr('Эндээс хуваалцсан'),
                                      style: AppTextStyles.title),
                                ])),
                        if (posts.isEmpty)
                          Padding(
                              padding: const EdgeInsets.fromLTRB(
                                  AppSpacing.page,
                                  0,
                                  AppSpacing.page,
                                  AppSpacing.page),
                              child: Text(
                                  tr('Энэ газартай холбоотой нийтлэл алга'),
                                  style: AppTextStyles.bodyMd.copyWith(
                                      color: AppColors.textSecondary))),
                        for (final post in posts)
                          ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.page,
                                  vertical: AppSpacing.x1),
                              leading: DiscoveryThumbnail(
                                  imageUrl: post['media_url'] as String?,
                                  placeholder: Icons.image_outlined,
                                  builder: (url) => isVideoUrl(url)
                                      ? PostGridThumbnail(
                                          url: url,
                                          playIcon: true,
                                          fallback: NetworkVideo(
                                              url: url, posterOnly: true))
                                      : AuthorizedImage(
                                          imageUrl: url,
                                          fit: BoxFit.cover,
                                          memCacheWidth: 300)),
                              title: Text(post['caption'] as String? ?? '',
                                  maxLines: 2, overflow: TextOverflow.ellipsis),
                              subtitle: Text(
                                  '@${(post['profiles'] as Map?)?['username'] ?? ''}'),
                              onTap: () => context.push('/post/${post['id']}')),
                      ]));
            }));
  }
}

/// One of the things to do with a place, in a row of equal ones.
class _PlaceAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  const _PlaceAction({required this.icon, required this.label, this.onTap});

  @override
  Widget build(BuildContext context) => Expanded(
      child: TextButton(
          onPressed: onTap,
          style: TextButton.styleFrom(
              foregroundColor: AppColors.textPrimary,
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.x2),
              shape: RoundedRectangleBorder(borderRadius: AppRadii.mdR)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 24, color: AppColors.accentText),
            const SizedBox(height: AppSpacing.x1),
            Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.labelMd),
          ])));
}
