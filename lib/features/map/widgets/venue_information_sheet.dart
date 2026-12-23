import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/night_owl_brand.dart';
import '../../../models/venue.dart';
import 'venue_operating_review.dart';
import '../../../core/l10n/tr.dart';

/// Public venue links use the place name/address, never the user's position.
Uri venueGoogleMapsUrl(Venue venue) {
  final address = venue.address?.trim();
  var query =
      '${venue.name}, ${address?.isNotEmpty == true ? address : tr('Улаанбаатар')}';
  query = String.fromCharCodes(query.runes.take(240));
  Uri build() => Uri.https(
      'www.google.com', '/maps/search/', {'api': '1', 'query': query});
  // Google Maps URLs have a 2,048 character limit, including URL encoding.
  while (build().toString().length > 2000) {
    final runes = query.runes.toList();
    query = String.fromCharCodes(runes.take(runes.length - 1));
  }
  return build();
}

Uri? venueWebsiteUrl(String? value) {
  final uri = Uri.tryParse(value?.trim() ?? '');
  if (uri == null ||
      !const {'https', 'http'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return uri;
}

Uri? venuePhoneUrl(String? value) {
  final first = value?.split(';').first.trim() ?? '';
  if (first.isEmpty || !RegExp(r'^\+?[0-9() \-]+$').hasMatch(first)) {
    return null;
  }
  final number = first.replaceAll(RegExp(r'[^0-9+]'), '');
  final digits = number.replaceAll('+', '').length;
  return digits >= 5 && digits <= 15 ? Uri(scheme: 'tel', path: number) : null;
}

String? venueRecordedHours(Venue venue) {
  final days = {
    'mon': tr('Даваа'),
    'tue': tr('Мягмар'),
    'wed': tr('Лхагва'),
    'thu': tr('Пүрэв'),
    'fri': tr('Баасан'),
    'sat': tr('Бямба'),
    'sun': tr('Ням')
  };
  final entries = <String>[
    for (final day in days.entries)
      if (venue.openingHours[day.key]?.trim().isNotEmpty == true)
        '${day.value}: ${venue.openingHours[day.key]!.trim()}',
  ];
  if (entries.isNotEmpty) return entries.join('\n');
  final start = venue.openTime?.trim();
  final end = venue.closeTime?.trim();
  return start?.isNotEmpty == true && end?.isNotEmpty == true
      ? '$start – $end'
      : null;
}

/// The hours of an OpenStreetMap record ("Mo-Su 11:00-00:00; PH off") in
/// words; what is not known stays as it was written.
String openHoursInWords(String raw) {
  final words = {
    'Mo': tr('Да'),
    'Tu': tr('Мя'),
    'We': tr('Лх'),
    'Th': tr('Пү'),
    'Fr': tr('Ба'),
    'Sa': tr('Бя'),
    'Su': tr('Ня'),
    'PH': tr('Баярын өдөр'),
    'off': tr('амарна'),
    'closed': tr('амарна'),
  };
  return raw
      .split(';')
      .map((part) => part
          .trim()
          .replaceAll('24/7', tr('Өдөр бүр, 24 цаг'))
          .replaceAll(RegExp(r'\bMo\s*-\s*Su\b'), tr('Өдөр бүр'))
          .replaceAllMapped(RegExp(r'\b(Mo|Tu|We|Th|Fr|Sa|Su|PH|off|closed)\b'),
              (m) => words[m[1]]!)
          .replaceAll('-', '–'))
      .where((part) => part.isNotEmpty)
      .join('\n');
}

/// Supplemental catalog places expose public information and directions.
/// They do not call community RPCs until a real backend venue has been matched.
class VenueInformationSheet extends StatefulWidget {
  final Venue venue;
  final Future<bool> Function(Uri)? openUri;
  const VenueInformationSheet({super.key, required this.venue, this.openUri});

  @override
  State<VenueInformationSheet> createState() => _VenueInformationSheetState();
}

class _VenueInformationSheetState extends State<VenueInformationSheet> {
  String? _error;
  bool _opening = false;

  Future<void> _open(Uri uri) async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _error = null;
    });
    try {
      final opened = await (widget.openUri?.call(uri) ??
          launchUrl(uri, mode: LaunchMode.externalApplication));
      if (mounted && !opened) {
        setState(() => _error = tr('Холбоос нээгдсэнгүй. Дахин оролдоорой.'));
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = tr('Холбоос нээгдсэнгүй. Дахин оролдоорой.'));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final venue = widget.venue;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final foreground =
        dark ? AppColors.textPrimaryDark : AppColors.textPrimaryLight;
    final muted =
        dark ? AppColors.textSecondaryDark : AppColors.textSecondaryLight;
    final surface = dark ? AppColors.bgSurfaceDark : AppColors.bgSurfaceLight;
    final website = venueWebsiteUrl(venue.websiteUrl);
    final phone = venuePhoneUrl(venue.phone);
    final source = venueWebsiteUrl(venue.sourceUrl ?? venue.locationSourceUrl);
    final ownedHours = venueRecordedHours(venue);
    final sourceHours = venue.sourceOpeningHours?.trim();
    final hours = ownedHours ??
        (sourceHours == null ? null : openHoursInWords(sourceHours));
    // Shown with showAppSheet: the theme draws the one drag handle above this
    // content, so the sheet starts directly with its title row (DS-02).
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: surface,
                  borderRadius: BorderRadius.circular(AppRadii.lg)),
              child: const NightOwlMark(size: 40),
            ),
            const SizedBox(width: 14),
            // Title, type and the "Хаах" button that pops this sheet.
            Expanded(
              child: AppSheetHeader(
                  title: venue.name,
                  subtitle: venue.typeLabel,
                  showClose: true,
                  padding: EdgeInsets.zero),
            ),
          ]),
          const SizedBox(height: 24),
          _info(
              AppIcons.venue,
              tr('Хаяг'),
              venue.address?.trim().isNotEmpty == true
                  ? venue.address!
                  : tr('Хаягийн дэлгэрэнгүй нэмэгдээгүй'),
              foreground,
              muted),
          if (hours?.isNotEmpty == true)
            _info(
                Icons.schedule_rounded,
                ownedHours == null
                    ? tr('OpenStreetMap-ийн цаг')
                    : tr('Газрын бүртгэлийн цаг'),
                hours!,
                foreground,
                muted),
          if (phone != null)
            _info(Icons.call_outlined, tr('Утас'),
                venue.phone!.split(';').first.trim(), foreground, muted),
          if (website != null)
            _info(Icons.language_rounded, tr('Вэбсайт'), website.host, foreground,
                muted),
          const SizedBox(height: 12),
          VenueOperatingReview(
            venueRefs: [
              venue.id,
              ...venue.catalogAliases,
              if (venue.sourceUrl != null) venue.sourceUrl!
            ],
            openUri: widget.openUri,
          ),
          const SizedBox(height: 20),
          // The sheet's one primary action (DS-03); the owl shows while any
          // link of this sheet is opening.
          GradientButton(
            label: tr('Google Maps-д харах'),
            size: GradientButtonSize.md,
            busy: _opening,
            icon: const Icon(Icons.map_outlined, size: 20),
            onPressed: () => _open(venueGoogleMapsUrl(venue)),
          ),
          TextButton.icon(
              icon: const Icon(Icons.photo_library_outlined),
              label: Text(tr('Нийтлэл, газрын дэлгэрэнгүй')),
              onPressed: () {
                Navigator.of(context).pop();
                context.push('/place/${Uri.encodeComponent(venue.id)}');
              }),
          if (website != null || phone != null) ...[
            const SizedBox(height: 10),
            // Secondary links (DS-03): md pills as wide as their label, like
            // place_screen, so they never outgrow the md primary above.
            Wrap(spacing: 10, runSpacing: 8, children: [
              if (phone != null)
                OutlineButton(
                    label: tr('Залгах'),
                    size: GradientButtonSize.md,
                    fullWidth: false,
                    icon: const Icon(Icons.call_outlined, size: 18),
                    onPressed: _opening ? null : () => _open(phone)),
              if (website != null)
                OutlineButton(
                    label: tr('Вэбсайт нээх'),
                    size: GradientButtonSize.md,
                    fullWidth: false,
                    icon: const Icon(Icons.language_rounded, size: 18),
                    onPressed: _opening ? null : () => _open(website)),
            ]),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!,
                style: TextStyle(
                    color: dark ? AppColors.dangerDark : AppColors.dangerLight,
                    fontSize: 13),
                semanticsLabel: _error),
          ],
          if (source != null) ...[
            const SizedBox(height: 16),
            TextButton.icon(
              onPressed: _opening ? null : () => _open(source),
              icon: const Icon(Icons.open_in_new_rounded, size: 15),
              label: Text(tr('{0} эх сурвалж', [venue.sourceLabel ?? tr('Байршлын')])),
            ),
          ],
          if (venue.sourceLabel == 'OpenStreetMap')
            TextButton(
              onPressed: _opening
                  ? null
                  : () =>
                      _open(Uri.https('www.openstreetmap.org', '/copyright')),
              style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  foregroundColor: muted,
                  visualDensity: VisualDensity.compact),
              child: const Text('© OpenStreetMap contributors · ODbL',
                  style: TextStyle(fontSize: 11)),
            ),
          if (venue.sourceRetrievedAt != null) ...[
            const SizedBox(height: 5),
            Text(
                tr('Мэдээлэл авсан: {0}', [venue.sourceRetrievedAt!.toIso8601String().split('T').first]),
                style: TextStyle(color: muted, fontSize: 11)),
          ],
        ]),
      ),
    );
  }

  Widget _info(IconData icon, String label, String value, Color foreground,
          Color muted) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 21, color: muted),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(label, style: TextStyle(color: muted, fontSize: 12)),
                const SizedBox(height: 3),
                Text(value,
                    style: TextStyle(
                        color: foreground, fontSize: 14, height: 1.4)),
              ])),
        ]),
      );
}
