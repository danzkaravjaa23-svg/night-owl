import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../models/user_profile.dart';
import '../../auth/providers/auth_provider.dart';
import '../../dm/widgets/search_field.dart';
import '../../feed/services/close_friends.dart';
import '../services/people_service.dart';
import '../../../core/l10n/tr.dart';

/// Who sees my close-friends stories. The people on the list come first, then
/// the ones I follow; anybody else is found by name. Every tick is saved at
/// once; the button at the foot is there to be done with it.
class CloseFriendsScreen extends ConsumerStatefulWidget {
  /// Opened by a story: the button shares it, and the page answers true.
  final bool share;
  const CloseFriendsScreen({super.key, this.share = false});
  @override
  ConsumerState<CloseFriendsScreen> createState() => _CloseFriendsScreenState();
}

class _CloseFriendsScreenState extends ConsumerState<CloseFriendsScreen> {
  final _search = TextEditingController();
  Timer? _debounce;
  int _asked = 0;

  /// On the list now, by id.
  final _on = <String>{};

  /// The ticks that are being saved, by id: false when one could not be.
  final _saving = <String, Future<bool>>{};
  bool _leaving = false;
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

  void _tap(PersonRow person) {
    final id = '${person['id']}';
    if (_leaving || _saving.containsKey(id)) return;
    // The keyboard of the search lies over the button.
    FocusManager.instance.primaryFocus?.unfocus();
    _saving[id] = _toggle(person, id).whenComplete(() {
      _saving.remove(id);
    });
  }

  /// Not before every tick is saved: one that could not be is taken back, and
  /// said here.
  Future<void> _done() async {
    setState(() => _leaving = true);
    final saved = await Future.wait(_saving.values);
    // Back was pressed meanwhile: another page is in front.
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    if (saved.contains(false)) return setState(() => _leaving = false);
    Navigator.pop(context, true);
  }

  Future<bool> _toggle(PersonRow person, String id) async {
    final on = !_on.contains(id);
    setState(() => on ? _on.add(id) : _on.remove(id));
    try {
      await ref.read(closeFriendsServiceProvider).set(id, on: on);
      if (!mounted) return true;
      // Found by name: stays in sight once the search is cleared.
      if (on && !_start.any((other) => other['id'] == id)) {
        _start = [person, ..._start];
      }
      ref.invalidate(closeFriendsProvider);
      return true;
    } catch (_) {
      if (!mounted) return false;
      setState(() => on ? _on.remove(id) : _on.add(id));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Хадгалж чадсангүй. Дахин оролдоно уу.'))));
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final searching = _search.text.trim().isNotEmpty;
    final people = searching ? _found : _start;
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppHeader.title(title: tr('Ойрын найзууд')),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
              AppSpacing.page, AppSpacing.x2, AppSpacing.page, AppSpacing.x3),
          child: GradientButton(
              key: const ValueKey('close-friends-done'),
              label: widget.share ? tr('Хуваалцах') : tr('Болсон'),
              busy: _leaving,
              // An empty list would show the story to nobody.
              onPressed: widget.share && _on.isEmpty ? null : _done),
        ),
      ),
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
      onChanged: (_) => _tap(person),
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
