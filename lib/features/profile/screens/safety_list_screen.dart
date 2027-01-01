import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../discovery/services/discovery_service.dart';
import '../services/block_report_service.dart';
import '../services/safety_controls.dart';
import '../widgets/mute_sheet.dart';
import '../../../core/l10n/tr.dart';

/// The three lists Instagram keeps in Settings: muted, story hidden from,
/// and blocked accounts, each with a way to undo.
enum SafetyList { muted, storyHidden, blocked }

extension on SafetyList {
  String get title => switch (this) {
        SafetyList.muted => tr('Дуугүй болгосон'),
        SafetyList.storyHidden => tr('Story-гоо нуусан'),
        SafetyList.blocked => tr('Блоклосон'),
      };
  String get empty => switch (this) {
        SafetyList.muted => tr('Та хэнийг ч дуугүй болгоогүй байна.'),
        SafetyList.storyHidden => tr('Таны story бүх дагагчид харагдана.'),
        SafetyList.blocked => tr('Та хэнийг ч блоклоогүй байна.'),
      };
  String get about => switch (this) {
        SafetyList.muted =>
          tr('Эдгээр хүмүүсийн нийтлэл эсвэл story таны feed-д харагдахгүй. '
              'Тэд үүнийг мэдэхгүй.'),
        SafetyList.storyHidden =>
          tr('Эдгээр хүмүүс таны story-г харахгүй. Тэд үүнийг мэдэхгүй.'),
        SafetyList.blocked =>
          tr('Блоклосон хүн таныг олж, мессеж бичиж, контентыг тань харж чадахгүй.'),
      };
}

class SafetyListScreen extends ConsumerStatefulWidget {
  final SafetyList list;
  const SafetyListScreen({super.key, required this.list});
  @override
  ConsumerState<SafetyListScreen> createState() => _SafetyListScreenState();
}

class _SafetyListScreenState extends ConsumerState<SafetyListScreen> {
  late Future<List<SafetyAccount>> _accounts = _load();
  final _busy = <String>{};

  Future<List<SafetyAccount>> _load() {
    final service = ref.read(safetyControlsProvider);
    return switch (widget.list) {
      SafetyList.muted => service.muted(),
      SafetyList.storyHidden => service.storyHidden(),
      SafetyList.blocked => service.blocked(),
    };
  }

  void _reload() => setState(() => _accounts = _load());

  Future<void> _undo(SafetyAccount account) async {
    if (_busy.contains(account.id)) return;
    setState(() => _busy.add(account.id));
    final messenger = ScaffoldMessenger.of(context);
    // Works also when this page is closed before the answer: the change is
    // made then, and the feed has to know.
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      switch (widget.list) {
        case SafetyList.muted:
          await ref
              .read(safetyControlsProvider)
              .setMute(account.id, posts: false, stories: false);
          refreshAfterMute(container.invalidate);
        case SafetyList.storyHidden:
          await ref
              .read(safetyControlsProvider)
              .setStoryHidden(account.id, hidden: false);
          container.invalidate(storyHiddenProvider);
        case SafetyList.blocked:
          final error = await BlockReportService.unblock(account.id);
          if (error != null) throw StateError(error);
          container.read(socialVersionProvider.notifier).state++;
          container.invalidate(blockedIdsProvider);
      }
      if (mounted) _reload();
    } catch (_) {
      messenger.showSnackBar(SnackBar(
          content: Text(tr('Хадгалж чадсангүй. Дахин оролдоно уу.'))));
    } finally {
      if (mounted) setState(() => _busy.remove(account.id));
    }
  }

  String _undoLabel(SafetyAccount account) => switch (widget.list) {
        SafetyList.muted => tr('Дуутай болгох'),
        SafetyList.storyHidden => tr('Харуулах'),
        SafetyList.blocked => tr('Блок цуцлах'),
      };

  String? _detail(SafetyAccount account) => switch (widget.list) {
        SafetyList.muted => switch (account.mute) {
            MuteState(posts: true, stories: true) => tr('Нийтлэл, story'),
            MuteState(posts: true) => tr('Нийтлэл'),
            MuteState(stories: true) => tr('Story##many'),
            _ => null,
          },
        _ => null,
      };

  Widget _row(SafetyAccount account) {
    final detail = _detail(account);
    final undo = OutlineButton(
        key: ValueKey('safety-undo-${account.id}'),
        label: _undoLabel(account),
        size: GradientButtonSize.sm,
        fullWidth: false,
        onPressed: _busy.contains(account.id) ? null : () => _undo(account));
    // Beside the button large text would leave the name no room.
    final under = MediaQuery.textScalerOf(context).scale(14) > 18;
    return ListTile(
      key: ValueKey('safety-${account.id}'),
      leading: AppAvatar(
          imageUrl: account.avatarUrl,
          initial: account.username.isEmpty
              ? '?'
              : account.username[0].toUpperCase(),
          size: 44),
      title: Text(
          account.username.isEmpty ? tr('Хэрэглэгч') : account.username),
      subtitle: detail == null && !under
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [if (detail != null) Text(detail), if (under) undo]),
      trailing: under ? null : undo,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.list.title)),
        body: FutureBuilder<List<SafetyAccount>>(
          future: _accounts,
          builder: (_, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              return Center(
                  child: TextButton.icon(
                      onPressed: _reload,
                      icon: const Icon(Icons.refresh),
                      label: Text(tr('Ачаалж чадсангүй. Дахин оролдох'))));
            }
            final accounts = snap.data ?? const [];
            return ListView(children: [
              Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Text(widget.list.about,
                      style: AppTextStyles.bodySm
                          .copyWith(color: AppColors.textSecondary))),
              if (accounts.isEmpty)
                Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(widget.list.empty,
                        textAlign: TextAlign.center,
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.textSecondary))),
              for (final account in accounts) _row(account),
            ]);
          },
        ),
      );
}
