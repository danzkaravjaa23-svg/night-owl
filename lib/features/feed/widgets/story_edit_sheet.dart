import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../models/story.dart';
import '../../../models/user_profile.dart';
import '../../discovery/widgets/venue_picker.dart';
import '../../profile/services/people_service.dart';
import '../providers/stories_provider.dart';
import '../services/hashtags.dart';
import 'mention_picker.dart';
import 'story_sticker.dart';
import 'tag_suggestions.dart';
import '../../../core/l10n/tr.dart';

/// Changes the words, the place and the tagged people of [story], which is
/// out already. Gives back the story as it is now, or null when nothing was
/// saved. [venueLoader] is for tests.
Future<Story?> showStoryEditSheet(BuildContext context, Story story,
        {VenueCatalogLoader? venueLoader}) =>
    showAppSheet<Story>(
        context: context,
        dark: true, // the viewer under it always is
        builder: (_) => StoryEditSheet(story: story, venueLoader: venueLoader));

class StoryEditSheet extends ConsumerStatefulWidget {
  final Story story;
  final VenueCatalogLoader? venueLoader;
  const StoryEditSheet({super.key, required this.story, this.venueLoader});

  @override
  ConsumerState<StoryEditSheet> createState() => _StoryEditSheetState();
}

class _StoryEditSheetState extends ConsumerState<StoryEditSheet> {
  static const _maxWords = 300;
  late final _caption = splitStoryCaption(widget.story.caption);
  late final _words = TextEditingController(text: _caption.words);
  late String? _venueRef = widget.story.venueRef;
  late String? _venueName = widget.story.venueName;

  /// The tagged people by id; the name is empty when it did not load.
  late final Map<String, String> _people = {
    for (final id in widget.story.mentions)
      id: widget.story.mentionNames[id] ?? ''
  };
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _words.dispose();
    super.dispose();
  }

  Future<void> _pickPlace() async {
    final place = await pickDiscoveryVenue(context,
        selectedRef: _venueRef,
        title: tr('Story-гийн байршил'),
        loader: widget.venueLoader,
        dark: true);
    if (place == null || !mounted) return;
    setState(() {
      _venueRef = place['ref'] as String;
      _venueName = place['name'] as String;
    });
  }

  Future<void> _tag() async {
    final person =
        await pickMention(context, tagged: _people.keys.toSet(), dark: true);
    if (person == null || !mounted) return;
    setState(() => _people[person.id] = person.name);
  }

  Future<void> _save() async {
    if (_saving) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final words = _words.text.trim();
      // An @name in the words tags that person as well.
      final named = mentionsIn(words);
      final people = {..._people};
      if (named.isNotEmpty) {
        for (final row in await ref.read(peopleServiceProvider).named(named)) {
          if (people.length >= maxStoryMentions) break;
          people.putIfAbsent(
              row['id'] as String,
              () => UserProfile.nameToShow(
                  row['username'] as String?, row['full_name'] as String?));
        }
        people.remove(widget.story.userId);
      }
      // The sticker of a video for older builds stays on the last line.
      final caption = joinStoryCaption(words, _caption.sticker);
      final status = await StoryService.edit(widget.story.id,
          caption: caption.isEmpty ? null : caption,
          venueRef: _venueRef,
          mentions: people.keys.toList());
      if (!mounted || !sheetOpen(context)) return;
      Navigator.of(context).pop(widget.story.edited(
          caption: caption.isEmpty ? null : caption,
          venueRef: _venueRef,
          venueName: _venueName,
          people: people,
          status: status));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = widget.story.isExpired
            ? tr('Энэ story-гийн 24 цаг дууссан байна.')
            : tr('Хадгалж чадсангүй. Дахин оролдоно уу.');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final photo = widget.story.mediaType != 'video';
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: AbsorbPointer(
          absorbing: _saving,
          child: SingleChildScrollView(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AppSheetHeader(
                      title: tr('Story засах'),
                      subtitle: photo
                          ? tr('Зураг дээрх бичиг, sticker зурагтаа нэгдсэн тул өөрчлөгдөхгүй.')
                          : null),
                  Padding(
                    padding: AppSpacing.pageH,
                    child: TextField(
                      key: const ValueKey('story-edit-words'),
                      controller: _words,
                      minLines: 1,
                      maxLines: 4,
                      maxLength: _maxWords,
                      style: AppTextStyles.bodyMd
                          .copyWith(color: scheme.onSurface),
                      decoration: InputDecoration(
                          hintText: tr('Тайлбар бичих... @нэр, #tag')),
                    ),
                  ),
                  TagSuggestions(
                      controller: _words,
                      maxLength: _maxWords,
                      padding: AppSpacing.pageH),
                  ListTile(
                    key: const ValueKey('story-edit-place'),
                    contentPadding: AppSpacing.pageH,
                    leading: Icon(_venueRef == null
                        ? AppIcons.venue
                        : AppIcons.venueActive),
                    title: Text(_venueName ?? tr('Байршил нэмэх'),
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: _venueRef == null
                        ? null
                        : IconButton(
                            tooltip: tr('Байршлыг хасах'),
                            icon: const Icon(AppIcons.close),
                            onPressed: () => setState(() {
                                  _venueRef = null;
                                  _venueName = null;
                                })),
                    onTap: _pickPlace,
                  ),
                  ListTile(
                    key: const ValueKey('story-edit-tag'),
                    contentPadding: AppSpacing.pageH,
                    leading: const Icon(Icons.alternate_email_rounded),
                    title: Text(tr('Хүн тэмдэглэх')),
                    enabled: _people.length < maxStoryMentions,
                    onTap: _tag,
                  ),
                  if (_people.isNotEmpty)
                    Padding(
                      padding: AppSpacing.pageH,
                      child: Wrap(spacing: AppSpacing.x2, children: [
                        for (final person in _people.entries)
                          InputChip(
                            key: ValueKey('story-edit-person-${person.key}'),
                            label: Text(
                                person.value.isEmpty ? tr('Хүн') : person.value),
                            deleteButtonTooltipMessage: tr('Хасах'),
                            onDeleted: () =>
                                setState(() => _people.remove(person.key)),
                          ),
                      ]),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.page,
                        AppSpacing.x3, AppSpacing.page, AppSpacing.x4),
                    child: Column(children: [
                      if (_error != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: AppSpacing.x2),
                          child: Text(_error!,
                              textAlign: TextAlign.center,
                              style: AppTextStyles.bodySm
                                  .copyWith(color: scheme.error)),
                        ),
                      GradientButton(
                          key: const ValueKey('story-edit-save'),
                          label: tr('Хадгалах'),
                          busy: _saving,
                          onPressed: _save),
                    ]),
                  ),
                ]),
          ),
        ),
      ),
    );
  }
}
