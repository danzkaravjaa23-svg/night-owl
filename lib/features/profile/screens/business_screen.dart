import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show CountOption, PostgrestException, SupabaseClient;
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/content_review_notice.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/supabase_service.dart';
import '../../../models/venue.dart';
import '../../auth/providers/auth_provider.dart';
import '../../events/providers/event_provider.dart';
import '../../events/providers/featured_events_provider.dart';
import '../widgets/place_request_note.dart';
import '../../../core/l10n/tr.dart';

class _BusinessData {
  final List<Venue> venues;
  /// moderation_status of each place: nobody but its owner sees one that waits.
  final Map<String, String?> review;
  final int posts;
  final List<Map<String, dynamic>> events;
  final int? guests;
  const _BusinessData(this.venues, this.review, this.posts, this.events, this.guests);
}
/// How many people are at my places now, without their names. Null on a
/// server that cannot count them yet (202612230102).
Future<int?> _guests(SupabaseClient client) async {
  try {
    return await client.rpc<int>('my_venue_guests');
  } on PostgrestException catch (error) {
    if (error.code == 'PGRST202') return null;
    rethrow;
  }
}
// Asked again on every visit: an event or a guest may have come meanwhile.
final _businessDataProvider = FutureProvider.autoDispose<_BusinessData>((ref) async {
  final me = ref.watch(sessionUserIdProvider);
  if (me == null) return const _BusinessData([], {}, 0, [], 0);
  final client = SupabaseService.client;
  final rows = await client.from('venues').select().eq('owner_id', me).order('name');
  final venues = rows.map((row) => Venue.fromJson(row)).where((v) => !v.isDemo).toList();
  final more = await Future.wait<dynamic>([
    client.from('posts').count(CountOption.exact).eq('user_id', me),
    client.from('events').select('id, title, starts_at, moderation_status').eq('organizer_id', me)
      .gte('starts_at', upcomingSince(DateTime.now())).order('starts_at', ascending: true),
    _guests(client),
  ]);
  return _BusinessData(venues,
    {for (final row in rows) row['id'] as String: row['moderation_status'] as String?},
    more[0] as int, (more[1] as List).cast<Map<String, dynamic>>(), more[2] as int?);
});

String _when(String startsAt) {
  final d = eventClock(DateTime.parse(startsAt));
  String two(int n) => '$n'.padLeft(2, '0');
  return tr('{0}-р сарын {1}, {2}:{3}', [d.month, d.day, two(d.hour), two(d.minute)]);
}

class BusinessScreen extends ConsumerStatefulWidget {
  const BusinessScreen({super.key});
  @override
  ConsumerState<BusinessScreen> createState() => _BusinessScreenState();
}
class _BusinessScreenState extends ConsumerState<BusinessScreen> {
  bool _busy = false, _cancelling = false;
  Future<void> _becomeBusiness() async {
    if (_busy) return;
    final me = SupabaseService.currentUser?.id;
    if (me == null) return;
    setState(() => _busy = true);
    try {
      await SupabaseService.client.from('profiles').update({'is_business': true})
        .eq('id', me).select('id').single();
      ref.invalidate(currentProfileProvider);
    } catch (_) {
      if (mounted) { ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Идэвхжүүлж чадсангүй. Дахин оролдоно уу')))); }
    } finally { if (mounted) setState(() => _busy = false); }
  }
  Future<void> _editVenue([String? id]) async {
    await context.push(Uri(path: AppRoutes.venueEdit, queryParameters: id == null ? null : {'id': id}).toString());
    if (mounted) ref.invalidate(_businessDataProvider);
  }
  Future<void> _cancel(Map<String, dynamic> event) async {
    final yes = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      title: Text(tr('Эвентийг цуцлах уу?')),
      content: Text(tr('«{0}» устаж, хэнд ч харагдахгүй болно. Буцаах боломжгүй.', [event['title']])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(tr('Болих##Keep event'))),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.dangerFill, foregroundColor: Colors.white),
          onPressed: () => Navigator.pop(dialog, true), child: Text(tr('Цуцлах##Cancel event'))),
      ]));
    final me = SupabaseService.currentUser?.id;
    if (yes != true || me == null || !mounted) return;
    setState(() => _cancelling = true);
    var gone = false;
    try {
      // A refused delete answers with no rows, not with an error.
      final rows = await SupabaseService.client.from('events').delete()
        .eq('id', event['id'] as String).eq('organizer_id', me).select('id');
      gone = rows.length == 1;
    } catch (_) {}
    if (!mounted) return;
    setState(() => _cancelling = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(gone
      ? tr('Эвент цуцлагдлаа') : tr('Эвентийг цуцалж чадсангүй. Дахин оролдоно уу'))));
    ref.invalidate(_businessDataProvider);
    ref.invalidate(upcomingEventsProvider);
    ref.invalidate(featuredEventsProvider);
  }
  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(currentProfileProvider);
    return Scaffold(backgroundColor: AppColors.bgBase,
      // Нэгдсэн толгой (DS-06): pop хийх хуудасгүй бол Профайл руу
      appBar: AppHeader.title(
          title: tr('Бизнес самбар'), fallbackLocation: AppRoutes.profile),
      body: ref.watch(_businessDataProvider).when(
        loading: () => Center(
          child: OwlLoading(message: tr('Бизнесийн мэдээлэл ачаалж байна'))),
        error: (_, __) => Center(child: TextButton(onPressed: () => ref.invalidate(_businessDataProvider),
          child: Text(tr('Мэдээлэл ачаалсангүй · Дахин оролдох')))),
        data: (data) => RefreshIndicator(onRefresh: () => ref.refresh(_businessDataProvider.future),
          child: ListView(physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
                20, 20, 20, 20 + MediaQuery.paddingOf(context).bottom),
            children: [
              Text(tr('Таны газрууд. Таны үйл явдал.'), style: AppTextStyles.h2),
              const SizedBox(height: 12),
              Text(tr('Өөрийн газрын мэдээлэл, зураг, ажиллах цаг болон эвентээ нэг дор удирдаарай.'),
                style: AppTextStyles.bodyMd.copyWith(color: AppColors.textSecondary)),
              const SizedBox(height: 20),
              // Бизнес хаяг идэвхжүүлэх — энэ хэсгийн primary (busy үед owl +
              // "түр хүлээнэ үү" дэлгэц уншигчид)
              if (profile.hasValue && profile.value != null && !profile.value!.isBusiness)
                GradientButton(label: tr('Бизнес хаяг идэвхжүүлэх'),
                  icon: const Icon(Icons.business_center_outlined),
                  busy: _busy, onPressed: _becomeBusiness),
              const SizedBox(height: 12),
              // Two columns sized from the available width (a fixed 170pt card
              // fell to one left-aligned column below 392pt); one column for
              // very large text, as in the admin panel.
              LayoutBuilder(builder: (context, c) {
                final w = MediaQuery.textScalerOf(context).scale(14) > 20
                    ? c.maxWidth : (c.maxWidth - 12) / 2;
                return Wrap(spacing: 12, runSpacing: 12, children: [
                  _stat(tr('Газрууд'), data.venues.length, w), _stat(tr('Пост'), data.posts, w),
                  _stat(tr('Удахгүй болох эвент'), data.events.length, w),
                  if (data.guests != null) _stat(tr('Идэвхтэй check-in'), data.guests!, w),
                ]);
              }),
              const SizedBox(height: 24),
              // Үйлдлүүд: primary + secondary (DS-03)
              GradientButton(label: tr('Эвент нэмэх'),
                icon: const Icon(Icons.event_outlined),
                onPressed: () async {
                  await context.push(AppRoutes.createEvent);
                  if (mounted) ref.invalidate(_businessDataProvider);
                }),
              const SizedBox(height: 12),
              if (data.venues.isEmpty && !ref.watch(canAddPlacesProvider))
                const PlaceRequestNote()
              else
                OutlineButton(label: data.venues.isEmpty ? tr('Газраа бүртгэх') : tr('Газрын мэдээлэл засах'),
                  icon: const Icon(Icons.storefront_outlined),
                  onPressed: () => _editVenue()),
              const SizedBox(height: 24),
              for (final venue in data.venues) _mine(data.review[venue.id], ListTile(
                // Газрын төрөл — emoji биш icon (DS-09)
                leading: Icon(AppIcons.venueType(venue.type)),
                title: Text(venue.name), subtitle: Text(venue.hasLocation
                  ? venue.district ?? venue.typeLabel : tr('Байршлаа бүртгэнэ үү')),
                trailing: const Icon(Icons.edit_outlined), onTap: () => _editVenue(venue.id))),
              if (data.events.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.x4),
                Text(tr('Таны эвентүүд'), style: AppTextStyles.h3),
                const SizedBox(height: AppSpacing.x2),
                for (final event in data.events) _mine(event['moderation_status'] as String?, ListTile(
                  leading: const Icon(Icons.event_outlined),
                  title: Text(event['title'] as String),
                  subtitle: Text(_when(event['starts_at'] as String)),
                  trailing: TextButton(onPressed: _cancelling ? null : () => _cancel(event),
                    child: Text(tr('Цуцлах'))))),
              ],
            ]))),
    );
  }
  /// One place or event of mine, with a word under it while others cannot see it.
  Widget _mine(String? status, Widget row) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.x2),
    child: Card(child: Column(children: [
      row,
      Padding(padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x4),
        child: ContentReviewNotice(status: status ?? 'approved')),
    ])));
  Widget _stat(String label, int value, double width) => Container(width: width, padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(color: AppColors.bgElevated,
                              boxShadow: AppColors.shadowSoft, borderRadius: BorderRadius.circular(AppRadii.lg)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('$value', style: AppTextStyles.h1), const SizedBox(height: 6),
      Text(label, style: AppTextStyles.bodySm),
    ]));
}
