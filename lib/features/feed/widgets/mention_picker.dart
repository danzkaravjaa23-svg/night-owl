import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../models/user_profile.dart';
import '../../auth/providers/auth_provider.dart';
import '../../profile/services/people_service.dart';
import '../../../core/l10n/tr.dart';

/// How many people one story can tag; the server keeps the same limit.
const maxStoryMentions = 20;

/// Asks whom to tag: the people I follow first, then whoever the search
/// finds. [tagged] are left out. Null when closed without choosing.
/// [title] and [subtitle] are for other lists of people (the staff of a place).
Future<({String id, String name})?> pickMention(BuildContext context,
        {Set<String> tagged = const {},
        bool dark = false,
        String? title,
        String? subtitle}) =>
    showAppSheet<({String id, String name})>(
        context: context,
        dark: dark,
        builder: (_) => _MentionPicker(
            tagged: tagged,
            title: title ?? tr('Хүн тэмдэглэх'),
            subtitle: subtitle ?? tr('Тэмдэглэсэн хүнд мэдэгдэл очно.')));

class _MentionPicker extends ConsumerStatefulWidget {
  final Set<String> tagged;
  final String title, subtitle;
  const _MentionPicker(
      {required this.tagged, required this.title, required this.subtitle});

  @override
  ConsumerState<_MentionPicker> createState() => _MentionPickerState();
}

class _MentionPickerState extends ConsumerState<_MentionPicker> {
  final _search = TextEditingController();
  List<PersonRow> _people = const [];
  bool _loading = true, _failed = false;
  Timer? _debounce;
  int _asked = 0;

  @override
  void initState() {
    super.initState();
    _load('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _typed(String text) {
    _debounce?.cancel();
    _debounce =
        Timer(const Duration(milliseconds: 300), () => _load(text.trim()));
  }

  Future<void> _load(String query) async {
    final request = ++_asked;
    setState(() => _loading = true);
    var found = const <PersonRow>[];
    var failed = false;
    final me = ref.read(sessionUserIdProvider);
    if (me != null) {
      final people = ref.read(peopleServiceProvider);
      try {
        found = query.isEmpty
            ? await people.following(me)
            : await people.search(query, me);
      } catch (_) {
        failed = true;
      }
    }
    // A late answer does not replace the one to what was typed since.
    if (!mounted || request != _asked) return;
    setState(() {
      _people = [
        for (final person in found)
          if (!widget.tagged.contains(person['id']) &&
              '${person['username'] ?? ''}'.isNotEmpty)
            person
      ];
      _failed = failed;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    // The sheet's own colours: it may be dark while the app is light.
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          AppSheetHeader(title: widget.title, subtitle: widget.subtitle),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.page),
            child: TextField(
              key: const ValueKey('mention-search'),
              controller: _search,
              autofocus: true,
              onChanged: _typed,
              style: AppTextStyles.bodyMd.copyWith(color: scheme.onSurface),
              decoration: InputDecoration(
                  hintText: tr('Нэрээр хайх...'),
                  prefixIcon: Icon(AppIcons.search, color: scheme.outline),
                  filled: true,
                  fillColor: scheme.surface,
                  isDense: true,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppRadii.md),
                      borderSide: BorderSide.none)),
            ),
          ),
          const SizedBox(height: AppSpacing.x2),
          // Gives way to the keyboard on a small phone.
          Flexible(
              child: SizedBox(
                  height: 340,
                  child: _loading
                      ? const Center(
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : _people.isEmpty
                          ? Center(
                              child: Padding(
                              padding: const EdgeInsets.all(AppSpacing.x6),
                              child: Text(
                                  _failed
                                      ? tr('Сүлжээний алдаа. Дахин оролдоно уу.')
                                      : _search.text.trim().isEmpty
                                          ? tr('Тэмдэглэх хүнийхээ нэрийг бичээрэй.')
                                          : tr('Хүн олдсонгүй.'),
                                  textAlign: TextAlign.center,
                                  style: AppTextStyles.bodyMd.copyWith(
                                      color: scheme.onSurfaceVariant)),
                            ))
                          : ListView.builder(
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              itemCount: _people.length,
                              itemBuilder: (_, i) => _row(_people[i], scheme),
                            ))),
        ]),
      ),
    );
  }

  Widget _row(PersonRow person, ColorScheme scheme) {
    final full = (person['full_name'] as String? ?? '').trim();
    final name = UserProfile.nameToShow(person['username'] as String?, full);
    return ListTile(
      key: ValueKey('mention-${person['id']}'),
      leading: AppAvatar(
          imageUrl: person['avatar_url'] as String?,
          initial: name.isEmpty ? '?' : name[0].toUpperCase(),
          size: 40),
      title: Text(name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyles.bodyMd.copyWith(color: scheme.onSurface)),
      subtitle: full.isEmpty || full == name
          ? null
          : Text(full,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodyXs
                  .copyWith(color: scheme.onSurfaceVariant)),
      onTap: () =>
          Navigator.of(context).pop((id: person['id'] as String, name: name)),
    );
  }
}
