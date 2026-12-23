import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../feed/providers/feed_provider.dart';
import '../../feed/providers/stories_provider.dart';
import '../services/safety_controls.dart';

/// Instagram "Mute": choose to stop seeing someone's posts and/or stories in
/// the feed. They are not told, and their profile still shows everything.
Future<void> showMuteSheet(BuildContext context,
        {required String userId, required String username}) =>
    showAppSheet<void>(
        context: context,
        builder: (_) => _MuteSheet(userId: userId, username: username));

class _MuteSheet extends ConsumerStatefulWidget {
  final String userId, username;
  const _MuteSheet({required this.userId, required this.username});
  @override
  ConsumerState<_MuteSheet> createState() => _MuteSheetState();
}

class _MuteSheetState extends ConsumerState<_MuteSheet> {
  MuteState? _value;
  bool _busy = false;
  String? _error;

  Future<void> _save(MuteState next) async {
    final before = _value ?? const MuteState();
    setState(() {
      _value = next;
      _busy = true;
      _error = null;
    });
    // The sheet may be closed before the answer: the feed has to know then too.
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await ref
          .read(safetyControlsProvider)
          .setMute(widget.userId, posts: next.posts, stories: next.stories);
      refreshAfterMute(container.invalidate);
    } catch (_) {
      if (mounted) {
        setState(() {
          _value = before;
          _error = 'Хадгалж чадсангүй. Дахин оролдоно уу.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = ref.watch(mutesProvider);
    final value = _value ?? saved.valueOrNull?[widget.userId];
    final loading = value == null && saved.isLoading;
    final current = value ?? const MuteState();
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('@${widget.username}-г дуугүй болгох',
                  style: AppTextStyles.h3),
              const SizedBox(height: 6),
              Text(
                  'Дуугүй болгосноо @${widget.username} мэдэхгүй. '
                  'Профайл руу нь орж бүх зүйлийг нь харж болно.',
                  style: AppTextStyles.bodySm
                      .copyWith(color: AppColors.textSecondary)),
              const SizedBox(height: 8),
              SwitchListTile(
                  key: const ValueKey('mute-posts'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Нийтлэл'),
                  subtitle: const Text('Feed-д нийтлэл нь харагдахгүй'),
                  value: current.posts,
                  onChanged: loading || _busy
                      ? null
                      : (on) => _save(
                          MuteState(posts: on, stories: current.stories))),
              SwitchListTile(
                  key: const ValueKey('mute-stories'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Story'),
                  subtitle: const Text('Story-ний мөрөнд харагдахгүй'),
                  value: current.stories,
                  onChanged: loading || _busy
                      ? null
                      : (on) =>
                          _save(MuteState(posts: current.posts, stories: on))),
              if (_error != null)
                Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(_error!,
                        style: const TextStyle(color: AppColors.error))),
            ]),
      ),
    );
  }
}

/// The feed and the story row read mutes on the server and here.
void refreshAfterMute(void Function(ProviderOrFamily) invalidate) {
  invalidate(mutesProvider);
  invalidate(feedProvider);
  invalidate(followingFeedProvider);
  invalidate(storiesProvider);
}

/// Instagram "Hide story from": turns hiding my story from [userId] on or
/// off and says so.
Future<void> setStoryHiddenFrom(BuildContext context,
    {required String userId,
    required String username,
    required bool hidden}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final messenger = ScaffoldMessenger.of(context);
  try {
    await container
        .read(safetyControlsProvider)
        .setStoryHidden(userId, hidden: hidden);
    container.invalidate(storyHiddenProvider);
    messenger.showSnackBar(SnackBar(
        content: Text(hidden
            ? 'Таны story @$username-д харагдахгүй боллоо.'
            : 'Таны story @$username-д дахин харагдана.')));
  } catch (_) {
    messenger.showSnackBar(
        const SnackBar(content: Text('Хадгалж чадсангүй. Дахин оролдоно уу.')));
  }
}
