import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../models/story.dart';
import '../../auth/providers/auth_provider.dart';
import '../providers/stories_provider.dart';
import '../../live/providers/live_provider.dart';
import '../screens/story_viewer_screen.dart';
import '../../../models/user_profile.dart';
import '../../../core/l10n/tr.dart';

/// The first tile always belongs to the signed-in user. The remaining tiles
/// are actual story authors; unavailable live broadcasts are not advertised.
class LiveStoryBar extends ConsumerWidget {
  final List<StoryRing> rings;

  /// True while a story is open. The page under it is seen through the fade,
  /// so it goes on living, and its sound with it.
  final ValueChanged<bool>? onStory;
  const LiveStoryBar({super.key, required this.rings, this.onStory});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rings = unexpiredRings(this.rings);
    final myProfile = ref.watch(currentProfileProvider).valueOrNull;
    final myId = ref.watch(sessionUserIdProvider);
    final ownIndex = rings.indexWhere((ring) => ring.userId == myId);
    final others = rings.where((ring) => ring.userId != myId).toList();
    // People I follow who are live right now come first, like Instagram.
    final lives = (ref.watch(activeLivesProvider).valueOrNull ?? const [])
        .where((live) => live.userId != myId)
        .toList();

    Future<void> openStory(String userId) async {
      // The row may have been on screen for a while: what ended meanwhile
      // can no longer be read and would open as an empty picture.
      final fresh = unexpiredRings(rings);
      final index = fresh.indexWhere((ring) => ring.userId == userId);
      if (index >= 0) {
        onStory?.call(true);
        await Navigator.of(context, rootNavigator: true).push(PageRouteBuilder(
          opaque: false,
          pageBuilder: (_, __, ___) =>
              StoryViewerScreen(rings: fresh, initialRingIndex: index),
          transitionsBuilder: (_, animation, __, child) =>
              FadeTransition(opacity: animation, child: child),
        ));
        onStory?.call(false);
      }
      if (context.mounted) ref.invalidate(storiesProvider);
    }

    final labelPainter = TextPainter(
      text: TextSpan(
          text: tr('Таны story'),
          style: AppTextStyles.bodyXs.copyWith(fontSize: 12, height: 1.2)),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(maxWidth: 68);
    final railHeight =
        78.0 + (labelPainter.height > 18 ? labelPainter.height : 18.0);
    labelPainter.dispose();
    return SizedBox(
      height: railHeight,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
        itemCount: others.length + lives.length + 1,
        itemBuilder: (_, index) {
          if (index == 0) {
            return _MyStoryItem(
              avatarUrl: myProfile?.avatarUrl,
              hasStory: ownIndex >= 0,
              onTap: () {
                if (ownIndex >= 0) {
                  openStory(myId!);
                } else {
                  context.push('/story/create');
                }
              },
              onAdd: () => context.push('/story/create'),
            );
          }
          if (index <= lives.length) {
            final live = lives[index - 1];
            return _LiveRingItem(
                key: ValueKey('story-live-${live.id}'),
                avatarUrl: live.avatarUrl,
                label: live.username.replaceAll('@', ''),
                onTap: () async {
                  await context.push('/live/view/${live.id}');
                  if (context.mounted) ref.invalidate(activeLivesProvider);
                });
          }
          final ring = others[index - 1 - lives.length];
          return _RingItem(
            // The rings change places as stories are seen: each keeps its own.
            key: ValueKey('story-ring-${ring.userId}'),
            avatarUrl: ring.author.avatarUrl,
            label: UserProfile.labelOf(ring.author),
            unseen: ring.hasUnseenStories,
            closeFriends: ring.closeFriends,
            onTap: () => openStory(ring.userId),
          );
        },
      ),
    );
  }
}

/// Someone live now: a red ring and a LIVE tag, as on Instagram.
class _LiveRingItem extends StatelessWidget {
  final String? avatarUrl;
  final String label;
  final VoidCallback onTap;
  const _LiveRingItem(
      {super.key,
      required this.avatarUrl,
      required this.label,
      required this.onTap});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: PressFeedback(
            child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadii.md),
          child: Column(children: [
            Stack(clipBehavior: Clip.none, children: [
              Container(
                width: 64,
                height: 64,
                padding: const EdgeInsets.all(3.5),
                decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                        colors: [Color(0xFFFF3D77), Color(0xFFFF7A3D)])),
                child: AppAvatar(
                    imageUrl: avatarUrl,
                    initial: label.isEmpty ? '?' : label[0],
                    size: 56),
              ),
              Positioned(
                  left: 0,
                  right: 0,
                  bottom: -6,
                  child: Center(
                      child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                              color: AppColors.error,
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                  color: AppColors.bgBase, width: 2)),
                          child: const Text('LIVE',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 9,
                                  fontWeight: FontWeight.w800))))),
            ]),
            const SizedBox(height: 6),
            _StoryLabel(label),
          ]),
        )),
      );
}

class _RingItem extends StatelessWidget {
  final String? avatarUrl;
  final String label;
  final bool unseen, closeFriends;
  final VoidCallback onTap;
  const _RingItem(
      {super.key,
      required this.avatarUrl,
      required this.label,
      required this.unseen,
      required this.closeFriends,
      required this.onTap});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: PressFeedback(
            child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadii.md),
          child: Column(children: [
            Container(
              width: 64,
              height: 64,
              padding: const EdgeInsets.all(3.5),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                    color: !unseen
                        ? AppColors.hairline2
                        : closeFriends
                            ? AppColors.closeFriends
                            : AppColors.accentStart,
                    width: unseen ? 2.4 : 1.8),
              ),
              child: AppAvatar(
                  imageUrl: avatarUrl,
                  initial: label.isEmpty ? '?' : label[0],
                  size: 56),
            ),
            const SizedBox(height: 6),
            _StoryLabel(label),
          ]),
        )),
      );
}

class _MyStoryItem extends StatelessWidget {
  final String? avatarUrl;
  final bool hasStory;
  final VoidCallback onTap;
  final VoidCallback onAdd;
  const _MyStoryItem(
      {required this.avatarUrl,
      required this.hasStory,
      required this.onTap,
      required this.onAdd});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Column(children: [
          Stack(clipBehavior: Clip.none, children: [
            // The picture alone said nothing to a screen reader.
            Semantics(
              button: true,
              label: hasStory ? tr('Таны story-г үзэх') : tr('Story нэмэх'),
              child: InkWell(
                onTap: onTap,
                customBorder: const CircleBorder(),
                child: Container(
                  width: 64,
                  height: 64,
                  padding: const EdgeInsets.all(3.5),
                  decoration: BoxDecoration(
                    color: AppColors.bgElevated,
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: hasStory
                            ? AppColors.accentStart
                            : AppColors.hairline2,
                        width: 1.8),
                  ),
                  child: AppAvatar(imageUrl: avatarUrl, size: 56),
                ),
              ),
            ),
            Positioned(
                right: -2,
                bottom: -2,
                child: Semantics(
                  button: true,
                  label: tr('Story нэмэх'),
                  child: InkWell(
                    onTap: onAdd,
                    customBorder: const CircleBorder(),
                    child: Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.accentStart,
                        border: Border.all(color: AppColors.bgBase, width: 2),
                      ),
                      child: const Icon(AppIcons.add,
                          color: Colors.white, size: 15),
                    ),
                  ),
                )),
          ]),
          const SizedBox(height: 6),
          InkWell(onTap: onTap, child: _StoryLabel(tr('Таны story'))),
        ]),
      );
}

class _StoryLabel extends StatelessWidget {
  final String label;
  const _StoryLabel(this.label);

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 68,
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: AppTextStyles.bodyXs.copyWith(
              fontSize: 12, height: 1.2, color: AppColors.textSecondary),
        ),
      );
}
