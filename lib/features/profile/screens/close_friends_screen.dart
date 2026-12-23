import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_header.dart';
import '../../../models/user_profile.dart';
import '../../auth/providers/auth_provider.dart';
import '../../dm/widgets/search_field.dart';
import '../../feed/services/close_friends.dart';
import '../services/people_service.dart';
import '../../../core/l10n/tr.dart';

/// Who sees my close-friends stories. The people on the list come first, then
/// the ones I follow; anybody else is found by name.
class CloseFriendsScreen extends ConsumerStatefulWidget {
  const CloseFriendsScreen({super.key});
  @override
  ConsumerState<CloseFriendsScreen> createState() => _CloseFriendsScreenState();
}

class _CloseFriendsScreenState extends ConsumerState<CloseFriendsScreen> {
  final _search = TextEditingController();
  Timer? _debounce;
  int _asked = 0;

  /// On the list now, by id.
  final _on = <String>{};
  final _busy = <String>{};
  List<PersonRow> _start = const [], _found = const [];
  bool _loading = true, _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final me = ref.read(sessionUserIdProvider);
    if (me == null) return setState(() => _loading = false);
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final (friends, following) = await (
        ref.read(closeFriendsServiceProvider).all(),
        ref.read(peopleServiceProvider).following(me, limit: 300)
      ).wait;
      if (!mounted) return;
      setState(() {
        _on
          ..clear()
          ..addAll([for (final person in friends) '${person['id']}']);
        _start = [
          ...friends,
          for (final person in following)
            if (!_on.contains(person['id'])) person
        ];
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  void _typed(String text) {
    _debounce?.cancel();
    final request = ++_asked;
    final query = text.trim();
    if (query.isEmpty) return setState(() => _found = const []);
    _debounce = Timer(const Duration(milliseconds: 300), () async {
      final me = ref.read(sessionUserIdProvider);
      if (me == null) return;
      final found = await ref
          .read(peopleServiceProvider)
          .search(query, me)
          .catchError((_) => const <PersonRow>[]);
      // A late answer does not replace the one to what was typed since.
      if (mounted && request == _asked) setState(() => _found = found);
    });
  }

  Future<void> _toggle(PersonRow person) async {
    final id = '${person['id']}';
    if (!_busy.add(id)) return;
    final on = !_on.contains(id);
    setState(() => on ? _on.add(id) : _on.remove(id));
    try {
      await ref.read(closeFriendsServiceProvider).set(id, on: on);
      if (!mounted) return;
      // Found by name: stays in sight once the search is cleared.
      if (on && !_start.any((other) => other['id'] == id)) {
        _start = [person, ..._start];
      }
      ref.invalidate(closeFriendsProvider);
    } catch (_) {
      if (!mounted) return;
      setState(() => on ? _on.remove(id) : _on.add(id));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Хадгалж чадсангүй. Дахин оролдоно уу.'))));
    } finally {
      _busy.remove(id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final searching = _search.text.trim().isNotEmpty;
    final people = searching ? _found : _start;
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppHeader.title(title: tr('Ойрын найзууд')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              AppSpacing.page, AppSpacing.x2, AppSpacing.page, AppSpacing.x3),
          child: Text(
              tr('"Ойрын найзууд"-д хуваалцсан story-г зөвхөн энд сонгосон '
              '{0} хүн харна. Жагсаалтад орсон, хасагдсаныг хэн ч мэдэхгүй.', [_on.length]),
              style: AppTextStyles.bodySm
                  .copyWith(color: AppColors.textSecondary)),
        ),
        Padding(
          padding: AppSpacing.pageH,
          child: SearchField(
              key: const ValueKey('close-friends-search'),
              controller: _search,
              hint: tr('Нэрээр хайх...'),
              onChanged: _typed),
        ),
        const SizedBox(height: AppSpacing.x2),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : _failed
                  ? Center(
                      child: TextButton(
                          onPressed: _load,
                          child: Text(tr('Ачаалж чадсангүй. Дахин оролдох'))))
                  : people.isEmpty
                      ? Center(
                          child: Text(
                              searching
                                  ? tr('Хүн олдсонгүй.')
                                  : tr('Нэрээр нь хайж нэмээрэй.'),
                              style: AppTextStyles.bodyMd
                                  .copyWith(color: AppColors.textSecondary)))
                      : ListView.builder(
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          itemCount: people.length,
                          itemBuilder: (_, i) => _row(people[i])),
        ),
      ]),
    );
  }

  Widget _row(PersonRow person) {
    final id = '${person['id']}';
    final full = (person['full_name'] as String? ?? '').trim();
    final name = UserProfile.nameToShow(person['username'] as String?, full);
    return CheckboxListTile(
      key: ValueKey('close-friend-$id'),
      value: _on.contains(id),
      onChanged: (_) => _toggle(person),
      activeColor: AppColors.closeFriends,
      checkboxShape: const CircleBorder(),
      secondary: AppAvatar(
          imageUrl: person['avatar_url'] as String?,
          initial: name.isEmpty ? '?' : name[0].toUpperCase(),
          size: 44),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: full.isEmpty || full == name
          ? null
          : Text(full, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}
