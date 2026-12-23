import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../models/user_profile.dart';
import '../../profile/services/people_service.dart';
import '../../../core/l10n/tr.dart';

/// Under the chats an inbox search found: everybody else with that name, so
/// a person who was never written to is found in the same field. A tap opens
/// the chat with them.
class PeopleToWrite extends ConsumerStatefulWidget {
  final String query, ownerId;

  /// Already shown among the chats above.
  final Set<String> exclude;

  /// What stands here when nobody is found.
  final Widget? empty;
  final VoidCallback? onReturn;
  const PeopleToWrite(
      {super.key,
      required this.query,
      required this.ownerId,
      this.exclude = const {},
      this.empty,
      this.onReturn});

  @override
  ConsumerState<PeopleToWrite> createState() => _PeopleToWriteState();
}

class _PeopleToWriteState extends ConsumerState<PeopleToWrite> {
  List<Map<String, dynamic>> _people = const [];
  Timer? _debounce;
  int _asked = 0;
  bool _searching = true;

  @override
  void initState() {
    super.initState();
    _ask();
  }

  @override
  void didUpdateWidget(PeopleToWrite old) {
    super.didUpdateWidget(old);
    if (old.query != widget.query || old.ownerId != widget.ownerId) _ask();
  }

  void _ask() {
    final asked = ++_asked;
    _searching = true;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () async {
      var found = const <Map<String, dynamic>>[];
      try {
        found = await ref
            .read(peopleServiceProvider)
            .search(widget.query, widget.ownerId, limit: 12);
      } catch (_) {
        // The chats above were found without the server.
      }
      if (!mounted || asked != _asked) return;
      setState(() {
        _people = found;
        _searching = false;
      });
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final people = [
      for (final person in _people)
        if (!widget.exclude.contains(person['id'])) person
    ];
    if (people.isEmpty) {
      return _searching
          ? const SizedBox.shrink()
          : widget.empty ?? const SizedBox.shrink();
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.page, AppSpacing.x3, AppSpacing.page, AppSpacing.x1),
        child: Text(tr('Бусад хүмүүс'), style: AppTextStyles.h3),
      ),
      for (final person in people) _row(person),
    ]);
  }

  Widget _row(Map<String, dynamic> person) {
    final handle = (person['username'] as String? ?? '').replaceAll('@', '');
    final own = (person['full_name'] as String? ?? '').trim();
    final name = UserProfile.nameToShow(handle, own);
    return ListTile(
      key: ValueKey('write-to-${person['id']}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.page),
      leading: AppAvatar(
          imageUrl: person['avatar_url'] as String?,
          initial: name.isEmpty ? '?' : name[0].toUpperCase(),
          size: 48),
      title: Text(name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyles.labelLg.copyWith(color: AppColors.textPrimary)),
      subtitle: own.isEmpty || own == name
          ? null
          : Text(own,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodySm
                  .copyWith(color: AppColors.textSecondary)),
      onTap: () => _open(person['id']),
    );
  }

  // A second tap while the chat is opening would open it twice, one page
  // on top of the other (the rows of chats have the same guard).
  bool _opening = false;

  Future<void> _open(Object? id) async {
    if (_opening) return;
    _opening = true;
    final onReturn = widget.onReturn;
    try {
      await context.push('/dm/$id');
    } finally {
      _opening = false;
    }
    onReturn?.call();
  }
}
