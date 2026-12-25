import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../auth/providers/auth_provider.dart';
import '../../profile/services/people_service.dart';
import '../services/hashtags.dart';
import '../../../core/l10n/tr.dart';

typedef _Suggestion = ({String tag, String? note, String? avatarUrl});

/// Offers people while an @name is being typed in [controller], and hashtags
/// already in use while a #tag is. Takes no room the rest of the time.
class TagSuggestions extends ConsumerStatefulWidget {
  final TextEditingController controller;

  /// The field's own limit; a choice that would break it is not offered.
  final int? maxLength;

  /// The only people offered (the members of a group), and no hashtags.
  final List<PersonRow> Function()? among;

  /// The field holds one name and nothing else: people are offered with or
  /// without an @ in front.
  final bool nameOnly;
  final EdgeInsets padding;
  const TagSuggestions(
      {super.key,
      required this.controller,
      this.maxLength,
      this.among,
      this.nameOnly = false,
      this.padding = EdgeInsets.zero});

  @override
  ConsumerState<TagSuggestions> createState() => _TagSuggestionsState();
}

class _TagSuggestionsState extends ConsumerState<TagSuggestions> {
  List<_Suggestion> _shown = const [];
  String? _asked; // what the last request was for: '@ab' or '#ab'
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(TagSuggestions old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final text = widget.controller.text.trim();
    final typed = widget.nameOnly
        ? text.isEmpty
            ? null
            : (start: 0, mention: true, query: text.replaceAll('@', ''))
        : tagBeingTyped(widget.controller.value);
    final key =
        typed == null ? null : '${typed.mention ? '@' : '#'}${typed.query}';
    if (key == _asked) return;
    _asked = key;
    _debounce?.cancel();
    if (typed == null) {
      if (_shown.isNotEmpty) setState(() => _shown = const []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 220),
        () => _load(key!, typed.mention, typed.query));
  }

  Future<void> _load(String key, bool mention, String query) async {
    List<_Suggestion> found;
    try {
      found = mention
          ? await _people(query)
          : widget.among != null
              ? const []
              : await _tags(query);
    } catch (_) {
      found = const []; // typing goes on without help
    }
    if (!mounted || _asked != key) return;
    setState(() => _shown = found);
  }

  Future<List<_Suggestion>> _people(String query) async {
    final me = ref.read(sessionUserIdProvider);
    if (me == null) return const [];
    final people = ref.read(peopleServiceProvider);
    final start = query.toLowerCase();
    String name(PersonRow row) =>
        ((row['handle'] ?? row['username']) as String? ?? '')
            .replaceAll('@', '');
    final among = widget.among?.call();
    final rows = among != null
        ? [
            for (final row in among)
              if (row['id'] != me &&
                  '${name(row)} ${row['full_name'] ?? ''}'
                      .toLowerCase()
                      .contains(start))
                row
          ]
        : query.isEmpty
            ? await people.following(me, limit: 20)
            : await people.search(query, me, limit: 20);
    final named = [
      for (final row in rows)
        if (name(row).isNotEmpty) row
    ];
    // Names that start with what was typed come first.
    bool starts(PersonRow row) => name(row).toLowerCase().startsWith(start);
    return [
      for (final row in [
        ...named.where(starts),
        ...named.where((row) => !starts(row))
      ])
        (
          tag: '@${name(row)}',
          note: row['full_name'] as String?,
          avatarUrl: row['avatar_url'] as String?
        )
    ];
  }

  Future<List<_Suggestion>> _tags(String query) async => [
        for (final entry
            in await ref.read(hashtagServiceProvider).popular(prefix: query))
          (tag: '#${entry.tag}', note: tr('{0} пост', [entry.posts]), avatarUrl: null)
      ];

  void _pick(String tag) {
    if (widget.nameOnly) {
      _asked = tag; // chosen: nothing more to offer
      setState(() => _shown = const []);
      widget.controller.value = TextEditingValue(
          text: tag, selection: TextSelection.collapsed(offset: tag.length));
      return;
    }
    final next = completeTag(widget.controller.value, tag);
    final limit = widget.maxLength;
    if (limit != null && next.text.characters.length > limit) return;
    widget.controller.value = next;
  }

  @override
  Widget build(BuildContext context) {
    if (_shown.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: widget.padding,
      child: SingleChildScrollView(
        key: const ValueKey('tag-suggestions'),
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final item in _shown)
            Padding(
              padding: const EdgeInsets.only(right: AppSpacing.x2),
              child: Material(
                color: AppColors.bgSurface,
                borderRadius: BorderRadius.circular(AppRadii.pill),
                child: InkWell(
                  key: ValueKey('tag-suggestion-${item.tag}'),
                  borderRadius: BorderRadius.circular(AppRadii.pill),
                  onTap: () => _pick(item.tag),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.x3, vertical: AppSpacing.x2),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (item.tag.startsWith('@')) ...[
                        AppAvatar(
                            imageUrl: item.avatarUrl,
                            initial: item.tag[1].toUpperCase(),
                            size: 26),
                        const SizedBox(width: AppSpacing.x2),
                      ],
                      Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item.tag,
                                style: AppTextStyles.labelMd
                                    .copyWith(color: AppColors.textPrimary)),
                            if (item.note?.trim().isNotEmpty ?? false)
                              Text(item.note!,
                                  style: AppTextStyles.bodyXs.copyWith(
                                      color: AppColors.textSecondary)),
                          ]),
                    ]),
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}
