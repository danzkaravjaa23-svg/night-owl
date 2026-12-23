import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../../core/router/app_router.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../map/providers/featured_venues_provider.dart';
import '../../map/providers/venue_provider.dart';
import '../../../core/l10n/tr.dart';

typedef _Row = ({
  String id,
  String name,
  String type,
  String status,
  bool hasLocation,
  bool featured,
  bool mine,
  String? tagline
});

final _adminVenuesProvider =
    FutureProvider.autoDispose<List<_Row>>((ref) async {
  final rows = await SupabaseService.client
      .rpc('admin_venues_for_featuring')
      .timeout(const Duration(seconds: 12));
  return [
    for (final r in (rows as List).cast<Map<String, dynamic>>())
      (
        id: r['venue_id'] as String,
        name: r['name'] as String? ?? '',
        type: r['venue_type'] as String? ?? '',
        status: r['moderation_status'] as String? ?? '',
        hasLocation: r['has_location'] == true,
        featured: r['featured'] == true,
        mine: r['mine'] == true,
        tagline: r['tagline'] as String?,
      )
  ];
});

/// Admins add places and choose which ones appear in "Онцлох газрууд".
/// The server rechecks the admin role on every call.
class AdminFeaturedVenuesScreen extends ConsumerStatefulWidget {
  const AdminFeaturedVenuesScreen({super.key});

  @override
  ConsumerState<AdminFeaturedVenuesScreen> createState() => _State();
}

class _State extends ConsumerState<AdminFeaturedVenuesScreen> {
  String? _saving;

  void _refresh() {
    ref.invalidate(_adminVenuesProvider);
    ref.invalidate(featuredVenuesProvider);
    ref.invalidate(venuesProvider);
  }

  Future<void> _set(_Row row, bool featured) async {
    if (_saving != null) return;
    String? tagline = row.tagline;
    if (featured) {
      final ctrl = TextEditingController(text: row.tagline ?? '');
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          backgroundColor: AppColors.bgElevated,
          title: Text(tr('Онцлох болгох'), style: AppTextStyles.h3),
          content: TextField(
            controller: ctrl,
            maxLength: 80,
            decoration: InputDecoration(
                labelText: tr('Богино тайлбар (заавал биш)'),
                hintText: 'Dining · Lounge · Karaoke'),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: Text(tr('Болих'))),
            FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: Text(tr('Онцлох'))),
          ],
        ),
      );
      tagline = ctrl.text.trim();
      ctrl.dispose();
      if (ok != true || !mounted) return;
    }
    setState(() => _saving = row.id);
    try {
      await SupabaseService.client.rpc('set_featured_venue', params: {
        'p_venue': row.id,
        'p_featured': featured,
        'p_tagline': tagline,
      }).timeout(const Duration(seconds: 12));
      _refresh();
    } on PostgrestException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.code == '22023'
              ? tr('Эхлээд энэ газрыг батлах шаардлагатай.')
              : tr('Хадгалж чадсангүй. Дахин оролдоно уу.'))));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Хадгалж чадсангүй. Дахин оролдоно уу.'))));
    } finally {
      if (mounted) setState(() => _saving = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final venues = ref.watch(_adminVenuesProvider);
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        backgroundColor: AppColors.bgBase,
        title: Text(tr('Онцлох газрууд'), style: AppTextStyles.h3),
        actions: [
          IconButton(
              tooltip: tr('Шинэчлэх'),
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded)),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('admin-add-venue'),
        onPressed: () async {
          await context.push('${AppRoutes.venueEdit}?new=1');
          if (mounted) _refresh();
        },
        icon: const Icon(Icons.add_location_alt_outlined),
        label: Text(tr('Газар нэмэх')),
      ),
      body: venues.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) => Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(tr('Ачаалж чадсангүй'), style: AppTextStyles.bodyMd),
            const SizedBox(height: 8),
            OutlinedButton(
                onPressed: _refresh, child: Text(tr('Дахин оролдох'))),
          ]),
        ),
        data: (rows) => rows.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(
                      tr('Одоогоор газар алга. "Газар нэмэх" товчоор эхний газраа нэмээрэй.'),
                      textAlign: TextAlign.center,
                      style: AppTextStyles.bodyMd
                          .copyWith(color: AppColors.textSecondary)),
                ),
              )
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(0, 8, 0, 96),
                itemCount: rows.length,
                separatorBuilder: (_, __) =>
                    Divider(height: 1, color: AppColors.hairline),
                itemBuilder: (_, i) {
                  final r = rows[i];
                  final approved = r.status == 'approved';
                  final note = [
                    if (r.type.isNotEmpty) r.type,
                    if (!approved) tr('шалгалтад байгаа'),
                    if (!r.hasLocation) tr('байршилгүй'),
                    if (r.featured && (r.tagline ?? '').isNotEmpty) r.tagline!,
                  ].join(' · ');
                  return ListTile(
                    // The editor only opens places this account added.
                    onTap: !r.mine
                        ? null
                        : () => context
                                .push('${AppRoutes.venueEdit}?id=${r.id}')
                                .then((_) {
                              if (mounted) _refresh();
                            }),
                    leading: Icon(
                        r.featured
                            ? Icons.local_fire_department_rounded
                            : Icons.place_outlined,
                        color: r.featured
                            ? const Color(0xFFFF2D55)
                            : AppColors.textSecondary),
                    title: Text(r.name,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: note.isEmpty
                        ? null
                        : Text(note,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: _saving == r.id
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : Switch(
                            key: ValueKey('featured-switch-${r.id}'),
                            value: r.featured,
                            onChanged: approved || r.featured
                                ? (v) => _set(r, v)
                                : null),
                  );
                },
              ),
      ),
    );
  }
}
