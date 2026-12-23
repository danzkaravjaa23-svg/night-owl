import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../models/story.dart';
import '../../../models/user_profile.dart';
import '../screens/highlight_edit_screen.dart';
import '../screens/story_viewer_screen.dart';
import '../services/highlights.dart';
import '../../../core/l10n/tr.dart';

/// The highlights of one person as a row of circles on their profile. My own
/// row starts with "+"; somebody else's is not there while it is empty.
class HighlightsRow extends ConsumerStatefulWidget {
  final UserProfile person;
  final bool mine;
  const HighlightsRow({super.key, required this.person, required this.mine});
  @override
  ConsumerState<HighlightsRow> createState() => _HighlightsRowState();
}

class _HighlightsRowState extends ConsumerState<HighlightsRow> {
  /// The highlight being opened.
  String? _opening;

  Future<void> _open(StoryHighlight highlight) async {
    if (_opening != null) return;
    setState(() => _opening = highlight.id);
    var stories = const <Story>[];
    try {
      stories = await ref.read(highlightsServiceProvider).stories(highlight);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _opening = null);
    if (stories.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Highlight-ийг нээж чадсангүй. Дахин оролдоно уу.'))));
      return;
    }
    final edit = await Navigator.of(context, rootNavigator: true).push<bool>(
        PageRouteBuilder(
            opaque: false,
            pageBuilder: (_, __, ___) => StoryViewerScreen(
                    highlight: highlight.title,
                    rings: [
                      StoryRing(
                          userId: widget.person.id,
                          author: widget.person,
                          stories: stories)
                    ]),
            transitionsBuilder: (_, animation, __, child) =>
                FadeTransition(opacity: animation, child: child)));
    if (edit == true && mounted) await editHighlight(context, highlight);
  }

  @override
  Widget build(BuildContext context) {
    final highlights =
        ref.watch(highlightsProvider(widget.person.id)).valueOrNull ??
            const <StoryHighlight>[];
    if (highlights.isEmpty && !widget.mine) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.x4),
      child: SingleChildScrollView(
        key: const ValueKey('highlights'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (widget.mine)
            _Circle(
                key: const ValueKey('highlight-new'),
                label: 'Highlight',
                hint: tr('Шинэ highlight'),
                onTap: () => editHighlight(context, null),
                child:
                    Icon(AppIcons.add, color: AppColors.textPrimary, size: 26)),
          for (final highlight in highlights)
            _Circle(
                key: ValueKey('highlight-${highlight.id}'),
                label: highlight.title,
                hint: 'Highlight: ${highlight.title}',
                onTap: () => _open(highlight),
                onLongPress: widget.mine
                    ? () => editHighlight(context, highlight)
                    : null,
                child: _opening == highlight.id
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : HighlightCover(highlight.cover)),
        ]),
      ),
    );
  }
}

/// The first picture of a highlight; a film icon when it has only videos.
class HighlightCover extends StatelessWidget {
  final String? url;
  const HighlightCover(this.url, {super.key});

  @override
  Widget build(BuildContext context) {
    final icon = Center(
        child: Icon(Icons.movie_outlined, color: AppColors.textSecondary));
    return SizedBox.expand(
        child: url == null
            ? icon
            : AuthorizedImage(
                imageUrl: url!,
                fit: BoxFit.cover,
                memCacheWidth: 200,
                placeholder: (_, __) => const SizedBox.shrink(),
                errorWidget: (_, __, ___) => icon));
  }
}

class _Circle extends StatelessWidget {
  final String label, hint;
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  const _Circle(
      {super.key,
      required this.label,
      required this.hint,
      required this.child,
      required this.onTap,
      this.onLongPress});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: hint,
        excludeSemantics: true,
        onTap: onTap,
        onLongPress: onLongPress,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x2),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                  width: 64,
                  height: 64,
                  alignment: Alignment.center,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle, color: AppColors.bgSurface),
                  child: child),
              const SizedBox(height: AppSpacing.x1),
              SizedBox(
                  width: 72,
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: AppTextStyles.labelSm
                          .copyWith(color: AppColors.textSecondary))),
            ]),
          ),
        ),
      );
}

/// Puts [story], one of mine, into a highlight: one I have, or a new one.
/// True when it was added.
Future<bool> addToHighlight(BuildContext context, Story story) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final service = container.read(highlightsServiceProvider);
  final messenger = ScaffoldMessenger.of(context);
  void failed() => messenger.showSnackBar(SnackBar(
      content: Text(tr('Highlight-д нэмж чадсангүй. Дахин оролдоно уу.'))));
  final List<StoryHighlight> mine;
  try {
    mine = await service.of(story.userId);
  } catch (_) {
    failed();
    return false;
  }
  if (!context.mounted) return false;
  // Nothing to choose between yet.
  final Object? choice = mine.isEmpty
      ? 'new'
      : await showAppSheet<Object>(
          context: context,
          dark: true,
          builder: (sheet) => SafeArea(
                top: false,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  AppSheetHeader(title: tr('Highlight-д нэмэх')),
                  Flexible(
                      child: ListView(shrinkWrap: true, children: [
                    ListTile(
                        key: const ValueKey('highlight-add-new'),
                        leading: const Icon(AppIcons.add),
                        title: Text(tr('Шинэ highlight')),
                        onTap: () => Navigator.pop(sheet, 'new')),
                    for (final highlight in mine)
                      ListTile(
                          key: ValueKey('highlight-add-${highlight.id}'),
                          leading: ClipOval(
                              child: SizedBox(
                                  width: 40,
                                  height: 40,
                                  child: HighlightCover(highlight.cover))),
                          title: Text(highlight.title),
                          trailing: highlight.storyIds.contains(story.id)
                              ? const Icon(Icons.check_rounded)
                              : null,
                          onTap: () => Navigator.pop(sheet, highlight)),
                  ])),
                ]),
              ));
  if (choice == null || !context.mounted) return false;
  if (choice is! StoryHighlight) {
    return editHighlight(context, null, chosen: {story.id});
  }
  if (choice.storyIds.contains(story.id)) return true;
  try {
    await service.save(
        id: choice.id,
        title: choice.title,
        stories: [...choice.storyIds, story.id]);
  } catch (_) {
    failed();
    return false;
  }
  container.invalidate(highlightsProvider(story.userId));
  messenger.showSnackBar(
      SnackBar(content: Text(tr('"{0}" highlight-д нэмэгдлээ', [choice.title]))));
  return true;
}
