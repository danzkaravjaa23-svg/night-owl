import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/chat_links.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/widgets/post_grid_thumbnail.dart';
import '../../../models/user_profile.dart';
import '../../auth/providers/auth_provider.dart' show sessionUserIdProvider;
import '../../discovery/screens/discovery_screen.dart' show DiscoveryThumbnail;
import '../../discovery/services/discovery_service.dart';
import '../../profile/utils/app_links.dart' show sharedWords;

/// What a message shares: a page of the app, by its kind and id.
typedef Shared = ({String kind, String id});

/// The post, profile or place [body] shares, when its only link is one.
Shared? sharedIn(String body) {
  final links = findLinks(body);
  if (links.length != 1) return null;
  final route = appRouteForLink(links.single.uri);
  if (route == null) return null;
  final parts = route.split('/'); // '', kind, id
  return (kind: parts[1], id: Uri.decodeComponent(parts[2]));
}

/// Whether nobody typed [body]: it is only the link, or what the share sheet
/// writes in front of it.
bool onlyShares(String body) {
  if (sharedIn(body) == null) return false;
  final link = findLinks(body).single;
  final words = (body.substring(0, link.start) + body.substring(link.end))
      .replaceAll(':', '')
      .trim();
  return words.isEmpty || sharedWords.contains(words);
}

/// The words of a message ([bubble]), its shared page as a card, or both.
Widget withSharedCard(String body,
    {required Widget bubble, required double maxWidth, required bool isMe}) {
  final shared = sharedIn(body);
  if (shared == null) return bubble;
  if (onlyShares(body)) {
    return SharedCard(shared, maxWidth: maxWidth, plain: bubble);
  }
  return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment:
          isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        bubble,
        const SizedBox(height: AppSpacing.x1),
        SharedCard(shared, maxWidth: maxWidth, plain: const SizedBox.shrink()),
      ]);
}

/// The row behind a [Shared]; null when it is gone or not for me to see.
/// Kept while the app runs once it came: a chat asks again at every scroll.
/// Null is not kept: whoever let me follow them since shows me their post.
final sharedRowProvider =
    FutureProvider.autoDispose.family<JsonRow?, Shared>((ref, shared) async {
  ref.watch(sessionUserIdProvider);
  ref.watch(socialVersionProvider);
  final client = SupabaseService.client;
  final row = await (switch (shared.kind) {
    'post' => client
        .from('posts')
        .select('id, caption, media_url, media_type, '
            'profiles!user_id (username, full_name, avatar_url)')
        .eq('id', shared.id)
        .maybeSingle(),
    'creator' => client
        .from('profiles')
        .select('id, username, full_name, avatar_url, followers_count')
        .eq('id', shared.id)
        .maybeSingle(),
    _ => client
        .from('venue_catalog')
        .select('ref, name, address, cover_url, venue_type')
        .eq('ref', shared.id)
        .maybeSingle(),
  })
      .timeout(const Duration(seconds: 12));
  if (row != null) ref.keepAlive();
  return row;
});

/// What a chat shows for a shared post, profile or place, instead of its
/// link. The bubble around it takes the taps. [plain] stands in while it
/// cannot be loaded.
class SharedCard extends ConsumerWidget {
  final Shared shared;
  final double maxWidth;
  final Widget plain;
  const SharedCard(this.shared,
      {super.key, required this.maxWidth, required this.plain});

  /// What was gone when it was drawn last: it stays as small while it is asked
  /// for again, or the chat would jump at every scroll.
  static final _small = <Shared>{};

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final post = shared.kind == 'post';
    final width =
        post ? maxWidth.clamp(0.0, 216.0) : maxWidth.clamp(0.0, 280.0);
    return ref.watch(sharedRowProvider(shared)).when(
        // As large as the card that comes: nothing moves in the chat.
        loading: () => _small.contains(shared)
            ? _gone(width)
            : _box(width, post ? width * 5 / 4 : 72, null),
        error: (_, __) => plain,
        data: (row) {
          if (row == null) {
            _small.add(shared);
            return _gone(width);
          }
          return post ? _post(row, width) : _row(row, width);
        });
  }

  Widget _box(double width, double height, Widget? child) => ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.lg),
      child: Container(
          width: width,
          constraints: BoxConstraints(minHeight: height),
          color: AppColors.bgSurface,
          child: child));

  Widget _gone(double width) => _box(
      width,
      0,
      Padding(
        padding: const EdgeInsets.all(AppSpacing.x3),
        child: Row(children: [
          Icon(Icons.visibility_off_outlined,
              size: 18, color: AppColors.textTertiary),
          const SizedBox(width: AppSpacing.x2),
          Expanded(
              child: Text(tr('Устсан эсвэл танд харагдахгүй байна'),
                  style: AppTextStyles.bodySm
                      .copyWith(color: AppColors.textSecondary))),
        ]),
      ));

  static const _shade = [Shadow(color: Colors.black54, blurRadius: 6)];

  Widget _post(JsonRow row, double width) {
    final author = (row['profiles'] as Map?)?.cast<String, dynamic>();
    final name = UserProfile.nameToShow(
        author?['username'] as String?, author?['full_name'] as String?);
    final url = row['media_url'] as String?;
    final caption = (row['caption'] as String? ?? '').trim();
    final video = row['media_type'] == 'video' || isVideoUrl(url);
    Widget scrim(Alignment from, Widget child, EdgeInsets padding) => Container(
          width: double.infinity,
          padding: padding,
          decoration: BoxDecoration(
              gradient: LinearGradient(
                  begin: from,
                  end: -from,
                  colors: const [Color(0xB3000000), Colors.transparent])),
          child: child,
        );
    return Semantics(
      button: true,
      label: [
        tr('Хуваалцсан пост'),
        if (name.isNotEmpty) name,
        if (caption.isNotEmpty) caption
      ].join(', '),
      excludeSemantics: true,
      child: _box(
          width,
          0,
          AspectRatio(
            aspectRatio: 4 / 5,
            child: Stack(fit: StackFit.expand, children: [
              if (url != null)
                PostGridThumbnail(
                    url: url,
                    fallback: video
                        ? NetworkVideo(
                            url: url, posterOnly: true, showPosterIcon: false)
                        : AuthorizedImage(
                            imageUrl: url,
                            fit: BoxFit.cover,
                            memCacheWidth: 600,
                            errorWidget: (_, __, ___) => Icon(
                                AppIcons.imageBroken,
                                color: AppColors.textTertiary))),
              if (video)
                const Center(
                    child: Icon(Icons.play_arrow_rounded,
                        size: 48, color: Colors.white, shadows: _shade)),
              Align(
                alignment: Alignment.topCenter,
                child: scrim(
                    Alignment.topCenter,
                    Row(children: [
                      AppAvatar(
                          imageUrl: author?['avatar_url'] as String?,
                          initial: name.isEmpty ? '?' : name[0].toUpperCase(),
                          size: 26,
                          onDark: true),
                      const SizedBox(width: AppSpacing.x2),
                      Expanded(
                          child: Text(name.isEmpty ? tr('Хэрэглэгч') : name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.labelMd.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700))),
                    ]),
                    const EdgeInsets.fromLTRB(10, 10, 10, 20)),
              ),
              if (caption.isNotEmpty)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: scrim(
                      Alignment.bottomCenter,
                      Text(caption,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodySm
                              .copyWith(color: Colors.white)),
                      const EdgeInsets.fromLTRB(12, 24, 12, 12)),
                ),
            ]),
          )),
    );
  }

  /// A person or a place: a picture, the name and one more line.
  Widget _row(JsonRow row, double width) {
    final person = shared.kind == 'creator';
    final name = person
        ? UserProfile.nameToShow(
            row['username'] as String?, row['full_name'] as String?)
        : row['name'] as String? ?? '';
    final followers = (row['followers_count'] as num?)?.toInt() ?? 0;
    final about = person
        ? followers == 1
            ? tr('{0} дагагч##one', [followers])
            : tr('{0} дагагч', [followers])
        : row['address'] as String? ?? '';
    return Semantics(
      button: true,
      label: [
        person ? tr('Хуваалцсан профайл') : tr('Хуваалцсан газар'),
        name,
        about
      ].join(', '),
      excludeSemantics: true,
      child: _box(
          width,
          72,
          Padding(
            padding: const EdgeInsets.all(10),
            child: Row(children: [
              if (person)
                AppAvatar(
                    imageUrl: row['avatar_url'] as String?,
                    initial: name.isEmpty ? '?' : name[0].toUpperCase(),
                    size: 52)
              else
                SizedBox.square(
                    dimension: 52,
                    child: DiscoveryThumbnail(
                        imageUrl: row['cover_url'] as String?,
                        placeholder:
                            AppIcons.venueType(row['venue_type'] as String?))),
              const SizedBox(width: AppSpacing.x3),
              Expanded(
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.labelLg.copyWith(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w700)),
                      if (about.isNotEmpty)
                        Text(about,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyles.bodyXs
                                .copyWith(color: AppColors.textSecondary)),
                    ]),
              ),
              Icon(AppIcons.forward, size: 18, color: AppColors.textTertiary),
            ]),
          )),
    );
  }
}
