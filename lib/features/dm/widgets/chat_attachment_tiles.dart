import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/services/media_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/chat_links.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../../core/widgets/photo_viewer.dart';
import '../../map/providers/venue_provider.dart';
import '../../map/services/nearby_places.dart';
import '../services/chat_attachments.dart';
import '../services/chat_media.dart' show isChatVideo;
import '../../../core/l10n/tr.dart';

void _failed(BuildContext context, String message) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));

/// Whether a photo or video of a chat can be kept on this phone.
bool get savesMedia => ChatFiles.instance.canSave;

/// Puts a photo or video of a chat among the phone's own, and says so.
Future<void> saveChatMedia(BuildContext context, String url) async {
  final messenger = ScaffoldMessenger.of(context);
  final sign = ProviderScope.containerOf(context, listen: false)
      .read(authorizedMediaSignerProvider);
  var said = tr('Хадгалж чадсангүй. Дахин оролдоно уу.');
  try {
    final name = Uri.parse(url).pathSegments.last;
    if (await ChatFiles.instance
        .save(await sign(url), name, video: isChatVideo(url))) {
      said = tr('Утсанд хадгаллаа');
    }
  } on PhotosNotAllowed {
    messenger.showSnackBar(permissionHint(
        tr('Зургийн санд нэмэх зөвшөөрлийг тохиргооноос нээнэ үү.')));
    return;
  } catch (error) {
    debugPrint('saving failed: $error');
  }
  messenger.showSnackBar(SnackBar(content: Text(said)));
}

Future<void> showChatPhoto(BuildContext context, String url) =>
    showPhotoViewer(context, url,
        onSave: savesMedia ? () => saveChatMedia(context, url) : null);

/// A photo in a chat; tap to see it whole.
class PhotoMessageTile extends StatelessWidget {
  final String url;
  final double maxWidth;
  const PhotoMessageTile(
      {super.key, required this.url, required this.maxWidth});

  // Named for a screen reader, as the video beside it is.
  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        image: true,
        label: tr('Зураг томруулж харах'),
        child: GestureDetector(
          onTap: () => showChatPhoto(context, url),
          child: ClipRRect(
            borderRadius: AppRadii.mdR,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: 320),
              child: AuthorizedImage(
                  imageUrl: url,
                  fit: BoxFit.cover,
                  memCacheWidth: 900,
                  errorWidget: (_, __, ___) => Container(
                      width: 160,
                      height: 120,
                      color: AppColors.bgSurface,
                      child: Icon(Icons.broken_image_outlined,
                          color: AppColors.textTertiary))),
            ),
          ),
        ),
      );
}

/// A document in a chat: its name and kind. It is downloaded and shown when
/// tapped.
class FileMessageTile extends StatefulWidget {
  final String url, name;
  final bool isMe;
  final BoxDecoration decoration;
  final double maxWidth;
  const FileMessageTile(
      {super.key,
      required this.url,
      required this.name,
      required this.isMe,
      required this.decoration,
      required this.maxWidth});

  @override
  State<FileMessageTile> createState() => _FileMessageTileState();
}

class _FileMessageTileState extends State<FileMessageTile> {
  bool _loading = false;

  Future<void> _open() async {
    if (_loading) return;
    setState(() => _loading = true);
    var opened = false;
    try {
      final url = await ProviderScope.containerOf(context, listen: false)
          .read(authorizedMediaSignerProvider)(widget.url);
      opened = await ChatFiles.instance.open(url, widget.name) ||
          await openExternalLink(Uri.parse(url));
    } catch (error) {
      debugPrint('chat file failed: $error');
    }
    if (!mounted) return;
    setState(() => _loading = false);
    if (!opened) _failed(context, tr('Файлыг нээж чадсангүй. Дахин оролдоно уу.'));
  }

  @override
  Widget build(BuildContext context) {
    final ink = widget.isMe ? Colors.white : AppColors.textPrimary;
    return Semantics(
      button: true,
      label: tr('Файл нээх'),
      child: GestureDetector(
        key: const ValueKey('file-message'),
        behavior: HitTestBehavior.opaque,
        onTap: _open,
        child: Container(
          constraints: BoxConstraints(maxWidth: widget.maxWidth),
          padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.x3, vertical: AppSpacing.x3),
          decoration: widget.decoration,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(
              width: 28,
              height: 28,
              child: _loading
                  ? Padding(
                      padding: const EdgeInsets.all(AppSpacing.x1),
                      child:
                          CircularProgressIndicator(strokeWidth: 2, color: ink))
                  : Icon(Icons.insert_drive_file_rounded, size: 28, color: ink),
            ),
            const SizedBox(width: AppSpacing.x2),
            Flexible(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(widget.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.labelMd.copyWith(color: ink)),
                    Text(fileExtension(widget.name).toUpperCase(),
                        style: AppTextStyles.bodyXs
                            .copyWith(color: ink.withValues(alpha: .8))),
                  ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// A place sent in a chat: a small map that opens the phone's maps app. With
/// a [name] it also says what the place is, and opens its page when it is
/// registered with Night Owl.
class LocationMessageTile extends ConsumerWidget {
  final LatLng at;
  final String? name;
  final double maxWidth;
  const LocationMessageTile(
      {super.key, required this.at, this.name, required this.maxWidth});

  Future<void> _open(BuildContext context) async {
    var opened = false;
    try {
      opened = await openExternalLink(locationLink(at));
    } catch (_) {}
    if (!opened && context.mounted) {
      _failed(context, tr('Газрын зургийг нээж чадсангүй.'));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = this.name;
    final venue = name == null
        ? null
        : placeNamed(
            ref.watch(venuesProvider).valueOrNull ?? const [], name, at);
    final about = venue == null
        ? ''
        : [venue.typeLabel, venue.address ?? venue.district]
            .whereType<String>()
            .where((part) => part.trim().isNotEmpty)
            .join(' · ');
    return Semantics(
      button: true,
      label: tr('Байршлыг газрын зураг дээр нээх'),
      child: GestureDetector(
        key: const ValueKey('location-message'),
        onTap: () => _open(context),
        child: ClipRRect(
          borderRadius: AppRadii.mdR,
          child: Container(
            width: maxWidth.clamp(0, 240),
            color: AppColors.bgSurface,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                height: 140,
                // Taps belong to the bubble, not to the map.
                child: IgnorePointer(
                  child: Stack(children: [
                    FlutterMap(
                      options: MapOptions(
                          initialCenter: at,
                          initialZoom: 16,
                          interactionOptions: const InteractionOptions(
                              flags: InteractiveFlag.none)),
                      children: [
                        TileLayer(
                          urlTemplate: AppConstants.mapTileUrl,
                          maxNativeZoom: 19,
                          userAgentPackageName: 'com.nightowl.ub.night_owl_ub',
                        ),
                      ],
                    ),
                    const Center(
                      child: Padding(
                        // The tip of the pin marks the place.
                        padding: EdgeInsets.only(bottom: AppSpacing.x8),
                        child: Icon(Icons.location_on_rounded,
                            size: 36, color: AppColors.dangerFill),
                      ),
                    ),
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.x1),
                        color: Colors.black54,
                        child: Text(AppConstants.mapAttribution,
                            style: AppTextStyles.bodyXs
                                .copyWith(color: Colors.white)),
                      ),
                    ),
                  ]),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.x3, vertical: AppSpacing.x2),
                child: Row(children: [
                  Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(name ?? tr('Байршил'),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.labelMd
                                  .copyWith(color: AppColors.textPrimary)),
                          if (about.isNotEmpty)
                            Text(about,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyles.bodyXs
                                    .copyWith(color: AppColors.textSecondary)),
                        ]),
                  ),
                  const SizedBox(width: AppSpacing.x2),
                  Text(tr('Нээх'),
                      style: AppTextStyles.labelMd
                          .copyWith(color: AppColors.accentText)),
                ]),
              ),
              if (venue != null && venue.communityEnabled)
                InkWell(
                  key: const ValueKey('location-message-place'),
                  onTap: () =>
                      context.push('/place/${Uri.encodeComponent(venue.id)}'),
                  child: Container(
                    width: double.infinity,
                    alignment: Alignment.center,
                    padding: const EdgeInsets.all(AppSpacing.x3),
                    color: AppColors.bgElevated,
                    child: Text(tr('Газрын мэдээлэл'),
                        style: AppTextStyles.labelMd
                            .copyWith(color: AppColors.accentText)),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}
