import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/widgets/authorized_media.dart';
import '../providers/featured_venues_provider.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../data/featured_places.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/l10n/tr.dart';

/// "Онцлох газрууд": a horizontal rail of highlighted places above the map.
class FeaturedPlacesRail extends ConsumerWidget {
  /// Bundled places; admin-featured venues from the server follow them.
  final List<FeaturedPlace> bundled;
  const FeaturedPlacesRail({super.key, this.bundled = kFeaturedPlaces});

  static String _key(String name) =>
      name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u0400-\u04ff]'), '');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final server = ref.watch(featuredVenuesProvider).valueOrNull ?? const [];
    final known = {for (final p in bundled) _key(p.name)};
    final places = [
      ...bundled,
      for (final p in server)
        if (!known.contains(_key(p.name))) p,
    ];
    if (places.isEmpty) return const SizedBox.shrink();
    // Cards grow with the user's text size so nothing overflows.
    final growth =
        (MediaQuery.textScalerOf(context).scale(14) - 14).clamp(0.0, 40.0);
    final cardHeight = 124.0 + growth * 4;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
          child: Row(children: [
            const Icon(Icons.local_fire_department_rounded,
                color: Color(0xFFFF2D55), size: 22),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('Онцлох газрууд'),
                      style: AppTextStyles.labelLg.copyWith(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.w800,
                          fontSize: 17)),
                  Text(tr('Night Owl-ын сонголт · энэ долоо хоног'),
                      style: AppTextStyles.bodyXs
                          .copyWith(color: AppColors.textSecondary)),
                ],
              ),
            ),
          ]),
        ),
        SizedBox(
          height: cardHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: places.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, i) => _FeaturedCard(place: places[i]),
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// Neon card: the glow pulses a few times when it appears, then stays lit
/// (finite, so tests and reduced-motion users get a still card).
class _FeaturedCard extends StatefulWidget {
  final FeaturedPlace place;
  const _FeaturedCard({required this.place});
  @override
  State<_FeaturedCard> createState() => _FeaturedCardState();
}

class _FeaturedCardState extends State<_FeaturedCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _glow = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1100), value: 1);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_glow.isAnimating && !MediaQuery.disableAnimationsOf(context)) {
      _pulse(3);
    }
  }

  Future<void> _pulse(int times) async {
    for (var n = 0; n < times && mounted; n++) {
      try {
        await _glow.reverse(from: 1).orCancel;
        await _glow.forward().orCancel;
      } on TickerCanceled {
        return;
      }
    }
  }

  @override
  void dispose() {
    _glow.dispose();
    super.dispose();
  }

  static const _neon = Color(0xFFFF2D55);
  static const _violet = Color(0xFF6A5CFF);

  @override
  Widget build(BuildContext context) {
    final place = widget.place;
    return Semantics(
      button: true,
      label: tr('{0}, онцлох газар', [place.name]),
      child: AnimatedBuilder(
        animation: _glow,
        builder: (context, child) {
          final t = 0.45 + 0.55 * _glow.value;
          return Container(
            width: 300,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadii.lg),
              gradient: const LinearGradient(
                  colors: [_neon, Color(0xFFB54385), _violet]),
              boxShadow: [
                BoxShadow(
                    color: _neon.withValues(alpha: 0.45 * t),
                    blurRadius: 22 * t,
                    spreadRadius: 1),
                BoxShadow(
                    color: _violet.withValues(alpha: 0.30 * t),
                    blurRadius: 30 * t,
                    offset: const Offset(6, 6)),
              ],
            ),
            padding: const EdgeInsets.all(1.6),
            child: child,
          );
        },
        child: Material(
          color: const Color(0xFF0B0A0E),
          borderRadius: BorderRadius.circular(18.4),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('featured-place-${place.id}'),
            onTap: () => place.venueId != null
                ? context.push('/venue/reviews/${place.venueId}')
                : showFeaturedPlaceSheet(context, place),
            child: Stack(children: [
              // Soft neon light behind the logo.
              const Positioned(
                left: -30,
                top: -30,
                child: IgnorePointer(
                  child: SizedBox(
                    width: 140,
                    height: 140,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(colors: [
                          Color(0x55FF2D55),
                          Color(0x00FF2D55),
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
                child: Row(children: [
                  SizedBox(
                    width: 78,
                    height: 66,
                    child: _FeaturedArt(place: place),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(AppRadii.pill),
                            gradient: const LinearGradient(
                                colors: [_neon, Color(0xFFFF7A3D)]),
                          ),
                          child: Text(tr('ОНЦЛОХ'),
                              style: AppTextStyles.bodyXs.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 10,
                                  letterSpacing: 0.8)),
                        ),
                        const SizedBox(height: 4),
                        Text(place.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyles.labelLg.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 17)),
                        Text(place.tagline,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyles.bodyXs
                                .copyWith(color: const Color(0xFFFF8FA3))),
                        const SizedBox(height: 2),
                        Row(children: [
                          const Icon(Icons.nightlife_rounded,
                              size: 13, color: Colors.white70),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(tr(place.hours),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyles.bodyXs
                                    .copyWith(color: Colors.white70)),
                          ),
                        ]),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded,
                      color: Colors.white54),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Details sheet: logo, description, address, hours and contact actions.
Future<void> showFeaturedPlaceSheet(
        BuildContext context, FeaturedPlace place) =>
    showAppSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0B0A0E),
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppRadii.xl))),
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: SizedBox(height: 120, child: _FeaturedArt(place: place)),
              ),
              const SizedBox(height: 12),
              Text(place.name,
                  style: AppTextStyles.h3.copyWith(color: Colors.white)),
              const SizedBox(height: 4),
              Text(place.tagline,
                  style: AppTextStyles.bodySm
                      .copyWith(color: const Color(0xFFFF8FA3))),
              const SizedBox(height: 12),
              Text(tr(place.description),
                  style: AppTextStyles.bodyMd
                      .copyWith(color: Colors.white, height: 1.45)),
              const SizedBox(height: 16),
              _InfoRow(icon: Icons.place_outlined, text: tr(place.address)),
              _InfoRow(icon: Icons.schedule_rounded, text: tr(place.hours)),
              if (place.bookingPhone != null)
                _InfoRow(
                    icon: Icons.event_seat_outlined,
                    text: tr('Захиалга: {0}', [_formatPhone(place.bookingPhone!)])),
              if (place.instagram != null)
                _InfoRow(
                    icon: Icons.camera_alt_outlined,
                    text: '@${place.instagram}'),
              const SizedBox(height: 16),
              Wrap(spacing: 10, runSpacing: 10, children: [
                _Action(
                    icon: Icons.directions_rounded,
                    label: tr('Чиглэл'),
                    uri: place.directionsUri),
                if (place.bookingPhone != null)
                  _Action(
                      icon: Icons.call_rounded,
                      label: tr('Захиалах'),
                      uri: Uri(scheme: 'tel', path: place.bookingPhone)),
                if (place.facebookUri != null)
                  _Action(
                      icon: Icons.facebook_rounded,
                      label: 'Facebook',
                      uri: place.facebookUri!),
                if (place.instagram != null)
                  _Action(
                      icon: Icons.camera_alt_outlined,
                      label: 'Instagram',
                      uri: Uri.https(
                          'www.instagram.com', '/${place.instagram}/')),
              ]),
            ],
          ),
        ),
      ),
    );

String _formatPhone(String digits) => digits.length == 8
    ? '${digits.substring(0, 4)} ${digits.substring(4)}'
    : digits;

class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String text;
  const _InfoRow({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: Colors.white70),
          const SizedBox(width: 10),
          Expanded(
              child: Text(text,
                  style: AppTextStyles.bodySm.copyWith(color: Colors.white))),
        ]),
      );
}

class _Action extends StatelessWidget {
  final IconData icon;
  final String label;
  final Uri uri;
  const _Action({required this.icon, required this.label, required this.uri});

  @override
  Widget build(BuildContext context) => FilledButton.tonalIcon(
        onPressed: () async {
          // Android throws on a tablet that has nothing to call with.
          final ok = await launchUrl(uri, mode: LaunchMode.externalApplication)
              .catchError((_) => false);
          if (!ok && context.mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(tr('Нээж чадсангүй'))));
          }
        },
        icon: Icon(icon, size: 18),
        label: Text(label),
      );
}

/// Bundled logo, the venue's cover photo, or a neon placeholder.
class _FeaturedArt extends StatelessWidget {
  final FeaturedPlace place;
  const _FeaturedArt({required this.place});

  @override
  Widget build(BuildContext context) {
    if (place.logoAsset.isNotEmpty) {
      return Image.asset(place.logoAsset, fit: BoxFit.contain);
    }
    final cover = place.coverUrl;
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.md),
      child: cover != null && cover.isNotEmpty
          ? AuthorizedImage(
              imageUrl: cover, fit: BoxFit.cover, memCacheWidth: 600)
          : const ColoredBox(
              color: Color(0xFF1A1420),
              child: Center(
                  child: Icon(Icons.nightlife_rounded,
                      color: Color(0xFFFF2D55), size: 34))),
    );
  }
}
