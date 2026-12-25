import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart';
import '../../feed/providers/follow_refresh.dart';
import '../providers/follow_provider.dart';

/// Follows or unfollows; the answer is 'following', 'requested' or 'none'.
/// Replaced in tests.
final followActionProvider =
    Provider<Future<String> Function(String id, bool follow)>(
        (_) => (id, follow) => DiscoveryService().follow(id, follow));

/// "Дагах" at the end of a row or on a card of a person. For somebody I
/// follow already there is none, as in Instagram's search; after a tap it
/// stays, to take the tap back.
class FollowButton extends ConsumerStatefulWidget {
  final String id;

  /// They follow me: the button offers to follow back.
  final bool followsMe;

  /// The person is known not to be followed (a suggestion): nothing is asked.
  final bool suggested;
  const FollowButton(this.id,
      {super.key, this.followsMe = false, this.suggested = false});

  @override
  ConsumerState<FollowButton> createState() => _FollowButtonState();
}

class _FollowButtonState extends ConsumerState<FollowButton> {
  String? _status; // since a tap here
  bool _busy = false;

  Future<void> _toggle() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final status = await ref.read(followActionProvider)(
          widget.id, (_status ?? 'none') == 'none');
      if (!mounted) return;
      _status = status;
      ref.invalidate(currentProfileProvider);
      refreshAfterFollow(ref.invalidate);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(tr('Дагаж чадсангүй. Дахин оролдоно уу.'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(sessionUserIdProvider);
    if (me == null || me == widget.id) return const SizedBox.shrink();
    if (!widget.suggested && _status == null) {
      final states = ref.watch(followStatesProvider).valueOrNull;
      if (states == null || states.containsKey(widget.id)) {
        return const SizedBox.shrink();
      }
    }
    return (_status ?? 'none') == 'none'
        ? GradientButton(
            label: widget.followsMe ? tr('Буцааж дагах') : tr('Дагах'),
            size: GradientButtonSize.sm,
            fullWidth: widget.suggested,
            busy: _busy,
            onPressed: _toggle)
        : OutlineButton(
            label: _status == 'requested' ? tr('Хүсэлттэй') : tr('Дагасан'),
            size: GradientButtonSize.sm,
            fullWidth: widget.suggested,
            icon: _busy ? const OwlLoading(size: 16, compact: true) : null,
            onPressed: _busy ? null : _toggle);
  }
}
