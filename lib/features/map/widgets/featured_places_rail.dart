import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';
import '../data/featured_places.dart';

/// "Онцлох газрууд": a horizontal rail of highlighted places above the map.
class FeaturedPlacesRail extends StatelessWidget {
  final List<FeaturedPlace> places;
  const FeaturedPlacesRail({super.key, this.places = kFeaturedPlaces});

  @override
  Widget build(BuildContext context) {
    if (places.isEmpty) return const SizedBox.shrink();
    // Cards grow with the user's text size so nothing overflows.
    final growth =
        (MediaQuery.textScalerOf(context).scale(14) - 14).clamp(0.0, 40.0);
    final cardHeight = 96.0 + growth * 4;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
          child: Text('Онцлох газрууд',
              style: AppTextStyles.labelLg.copyWith(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: 16)),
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

class _FeaturedCard extends StatelessWidget {
  final FeaturedPlace place;
  const _FeaturedCard({required this.place});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: '${place.name}, онцлох газар',
        child: Material(
          color: const Color(0xFF0B0A0E),
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('featured-place-${place.id}'),
            onTap: () => showFeaturedPlaceSheet(context, place),
            child: Container(
              width: 280,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: const Color(0x66FF2D55), width: 1),
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF1A0B10), Color(0xFF0B0A0E)],
                ),
              ),
              child: Row(children: [
                SizedBox(
                  width: 64,
                  height: 52,
                  child: Image.asset(place.logoAsset, fit: BoxFit.contain),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(place.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.labelLg.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Text(place.tagline,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodyXs
                              .copyWith(color: const Color(0xFFFF8FA3))),
                      const SizedBox(height: 2),
                      Text(place.hours,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodyXs
                              .copyWith(color: Colors.white70)),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ),
      );
}

/// Details sheet: logo, description, address, hours and contact actions.
Future<void> showFeaturedPlaceSheet(
        BuildContext context, FeaturedPlace place) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0B0A0E),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: SizedBox(
                    height: 120,
                    child: Image.asset(place.logoAsset, fit: BoxFit.contain)),
              ),
              const SizedBox(height: 12),
              Text(place.name,
                  style: AppTextStyles.h3.copyWith(color: Colors.white)),
              const SizedBox(height: 4),
              Text(place.tagline,
                  style: AppTextStyles.bodySm
                      .copyWith(color: const Color(0xFFFF8FA3))),
              const SizedBox(height: 12),
              Text(place.description,
                  style: AppTextStyles.bodyMd
                      .copyWith(color: Colors.white, height: 1.45)),
              const SizedBox(height: 16),
              _InfoRow(icon: Icons.place_outlined, text: place.address),
              _InfoRow(icon: Icons.schedule_rounded, text: place.hours),
              if (place.bookingPhone != null)
                _InfoRow(
                    icon: Icons.event_seat_outlined,
                    text: 'Захиалга: ${_formatPhone(place.bookingPhone!)}'),
              if (place.instagram != null)
                _InfoRow(
                    icon: Icons.camera_alt_outlined,
                    text: '@${place.instagram}'),
              const SizedBox(height: 16),
              Wrap(spacing: 10, runSpacing: 10, children: [
                _Action(
                    icon: Icons.directions_rounded,
                    label: 'Чиглэл',
                    uri: place.directionsUri),
                if (place.bookingPhone != null)
                  _Action(
                      icon: Icons.call_rounded,
                      label: 'Захиалах',
                      uri: Uri(scheme: 'tel', path: place.bookingPhone)),
                if (place.instagram != null)
                  _Action(
                      icon: Icons.open_in_new_rounded,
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
          final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
          if (!ok && context.mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(const SnackBar(content: Text('Нээж чадсангүй')));
          }
        },
        icon: Icon(icon, size: 18),
        label: Text(label),
      );
}
