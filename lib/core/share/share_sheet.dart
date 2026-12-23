import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/app_colors.dart';
import '../theme/app_icons.dart';
import '../theme/app_radii.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';
import '../widgets/app_avatar.dart';
import '../widgets/app_sheet.dart';
import 'app_share.dart';
import 'qr_sheet.dart';
import 'share_chats.dart';
import '../l10n/tr.dart';

export 'app_share.dart' show ShareContent;

String get shareCopiedText => tr('Холбоос хуулагдлаа');
String shareCopyFailedText(String link) => tr('Хуулж чадсангүй — {0}', [link]);

/// An extra target in the share sheet's last row, e.g. "Story-доо нэмэх".
/// The sheet closes first, then [onSelected] runs.
class ShareAction {
  const ShareAction(
      {required this.key,
      required this.label,
      required this.icon,
      required this.onSelected});

  final Key key;
  final String label;
  final IconData icon;
  final VoidCallback onSelected;
}

/// The share sheet: with [chatMessage], first the people the user chats
/// with (tap to send them [chatMessage] in Messages, as in Instagram); then
/// the apps the link can go to directly (Messenger, Facebook, Instagram,
/// Telegram, ...), then "Холбоос хуулах" and "Бусад" (the phone's own share
/// sheet), and [actions] after them. Messages appear after the sheet
/// closes, on [context]'s ScaffoldMessenger.
///
/// [wrap] lets a screen wrap the sheet, e.g. reels set the navigation bar
/// style around their sheets.
Future<void> showShareSheet(BuildContext context, ShareContent content,
    {String? chatMessage,
    List<ShareAction> actions = const [],
    Widget Function(BuildContext sheetContext, Widget sheet)? wrap}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return showAppSheet<void>(
    context: context,
    builder: (sheetContext) {
      final sheet = ShareSheet(
          content: content,
          chatMessage: chatMessage,
          actions: actions,
          messenger: messenger);
      return wrap == null ? sheet : wrap(sheetContext, sheet);
    },
  );
}

class ShareSheet extends ConsumerStatefulWidget {
  const ShareSheet(
      {super.key,
      required this.content,
      this.chatMessage,
      this.actions = const [],
      this.messenger});

  final ShareContent content;

  /// Sent to a chat picked in the sheet; null hides the chats row.
  final String? chatMessage;
  final List<ShareAction> actions;
  final ScaffoldMessengerState? messenger;

  @override
  ConsumerState<ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends ConsumerState<ShareSheet> {
  late final AppShare _share = ref.read(appShareProvider);
  List<ShareOption>? _options;

  @override
  void initState() {
    super.initState();
    // App icons in physical pixels for the 56 px discs (sharp on 3x screens).
    final views = WidgetsBinding.instance.platformDispatcher.views;
    final ratio = views.isEmpty ? 3.0 : views.first.devicePixelRatio;
    final iconPx = (_markSize * ratio).round().clamp(96, 256);
    _share.options(iconSize: iconPx).then((options) {
      if (mounted) setState(() => _options = options);
    }, onError: (Object _) {
      if (mounted) setState(() => _options = const []);
    });
  }

  static void _snack(ScaffoldMessengerState? messenger, String text) {
    if (messenger == null || !messenger.mounted) return;
    messenger.showSnackBar(SnackBar(
        content: Text(text), duration: const Duration(seconds: 2)));
  }

  /// Copies the link when [opened] fails, or always when the app cannot
  /// report whether it opened ([copyToo]).
  static Future<void> _fallback(AppShare share, Future<bool> opened,
      String link, ScaffoldMessengerState? messenger,
      {bool copyToo = false}) async {
    final ok = await opened;
    if (ok && !copyToo) return;
    final copied = await share.copy(link);
    _snack(messenger, copied ? shareCopiedText : shareCopyFailedText(link));
  }

  // Each handler starts the launch before anything else is awaited, so a
  // browser still counts it as part of the tap; then the sheet closes.
  void _send(ShareOption option, Rect origin) {
    final share = _share;
    final content = widget.content;
    final messenger = widget.messenger;
    final opened = share.send(option, content, origin: origin);
    final copyToo = share.copiesToo(option);
    Navigator.of(context).pop();
    unawaited(
        _fallback(share, opened, content.url, messenger, copyToo: copyToo));
  }

  void _system(Rect origin) {
    final share = _share;
    final content = widget.content;
    final messenger = widget.messenger;
    final opened = share.system(content, origin: origin);
    Navigator.of(context).pop();
    unawaited(_fallback(share, opened, content.url, messenger));
  }

  void _copy() {
    final link = widget.content.url;
    final messenger = widget.messenger;
    final copying = _share.copy(link);
    Navigator.of(context).pop();
    unawaited(copying.then((copied) =>
        _snack(messenger, copied ? shareCopiedText : shareCopyFailedText(link))));
  }

  @override
  Widget build(BuildContext context) {
    final options = _options;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.x4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppSheetHeader(
                title: tr('Хуваалцах'),
                subtitle: widget.content.title,
                showClose: true),
            if (widget.chatMessage != null)
              _ChatRow(
                  message: widget.chatMessage!, messenger: widget.messenger),
            if (options == null)
              const _TargetRow(loading: true, children: [])
            else if (options.isNotEmpty)
              _TargetRow(children: [
                // The Builder gives each button its own place on the screen:
                // the phone's share sheet has to be told where it comes from.
                for (final option in options)
                  Builder(
                    builder: (target) => _ShareTarget(
                      key: ValueKey('share-${option.app.name}'),
                      label: option.app.label,
                      mark: _AppMark(option),
                      onTap: () => _send(option, shareOriginOf(target)),
                    ),
                  ),
              ]),
            _TargetRow(children: [
              _ShareTarget(
                key: const ValueKey('share-copy'),
                label: tr('Холбоос хуулах'),
                mark: const _ActionMark(AppIcons.link),
                onTap: _copy,
              ),
              if (canShowQr)
                _ShareTarget(
                  key: const ValueKey('share-qr'),
                  label: tr('QR код'),
                  mark: const _ActionMark(Icons.qr_code_rounded),
                  onTap: () {
                    final navigator = Navigator.of(context);
                    navigator.pop();
                    showQrSheet(navigator.context, widget.content);
                  },
                ),
              if (_share.systemShareAvailable)
                Builder(
                  builder: (target) => _ShareTarget(
                    key: const ValueKey('share-system'),
                    label: tr('Бусад'),
                    mark: const _ActionMark(AppIcons.more),
                    onTap: () => _system(shareOriginOf(target)),
                  ),
                ),
              for (final action in widget.actions)
                _ShareTarget(
                  key: action.key,
                  label: action.label,
                  mark: _ActionMark(action.icon),
                  onTap: () {
                    Navigator.of(context).pop();
                    action.onSelected();
                  },
                ),
            ]),
          ],
        ),
      ),
    );
  }
}

const double _markSize = 56;
const double _targetWidth = 76;

/// The people the user chats with, newest first: tap one to send them the
/// message. The sheet stays open, so it can go to several people; a sent
/// chat shows a check. Hidden when there are no chats or they cannot load.
class _ChatRow extends ConsumerStatefulWidget {
  const _ChatRow({required this.message, this.messenger});

  final String message;
  final ScaffoldMessengerState? messenger;

  @override
  ConsumerState<_ChatRow> createState() => _ChatRowState();
}

class _ChatRowState extends ConsumerState<_ChatRow> {
  late final ShareChats _chats = ref.read(shareChatsProvider);
  late final Future<List<ShareChat>> _load = _chats.recent();
  final _sending = <String>{};
  final _sent = <String>{};

  Future<void> _send(ShareChat chat) async {
    if (_sending.contains(chat.id) || _sent.contains(chat.id)) return;
    setState(() => _sending.add(chat.id));
    var ok = true;
    var failed = shareChatFailedText;
    try {
      await _chats.send(chat, widget.message);
    } catch (error) {
      ok = false;
      // It may still have arrived: a blind second tap would send it twice.
      if (error is TimeoutException) {
        failed = tr('Илгээсэн эсэхийг баталж чадсангүй. '
            'Давтан илгээхээс өмнө яриагаа шалгаарай.');
      }
    }
    if (!mounted) {
      if (!ok) _ShareSheetState._snack(widget.messenger, failed);
      return;
    }
    setState(() {
      _sending.remove(chat.id);
      if (ok) _sent.add(chat.id);
    });
    if (!ok) _ShareSheetState._snack(widget.messenger, failed);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<ShareChat>>(
        future: _load,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const _TargetRow(loading: true, children: []);
          }
          final chats = snap.data ?? const <ShareChat>[];
          if (chats.isEmpty) return const SizedBox.shrink();
          return _TargetRow(children: [
            for (final chat in chats)
              _ShareTarget(
                key: ValueKey('share-chat-${chat.id}'),
                label: _sent.contains(chat.id) ? tr('Илгээсэн') : chat.name,
                semanticLabel: _sent.contains(chat.id)
                    ? tr('{0}, илгээсэн', [chat.name])
                    : tr('{0} руу илгээх', [chat.name]),
                mark: _ChatMark(
                    chat: chat,
                    sending: _sending.contains(chat.id),
                    sent: _sent.contains(chat.id)),
                onTap: () => _send(chat),
              ),
          ]);
        },
      );
}

class _ChatMark extends StatelessWidget {
  const _ChatMark(
      {required this.chat, required this.sending, required this.sent});

  final ShareChat chat;
  final bool sending;
  final bool sent;

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: _markSize,
        child: Stack(clipBehavior: Clip.none, children: [
          chat.isGroup
              ? const CircleAvatar(
                  radius: _markSize / 2,
                  backgroundColor: AppColors.accentStart,
                  child: Icon(Icons.groups_rounded, color: Colors.white))
              : AppAvatar(
                  imageUrl: chat.avatarUrl,
                  initial: chat.name.isEmpty ? '?' : chat.name[0].toUpperCase(),
                  size: _markSize),
          if (sending)
            const Positioned.fill(
              child: Padding(
                padding: EdgeInsets.all(AppSpacing.x1),
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          if (sent)
            Positioned(
              right: 0,
              bottom: 0,
              child: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: AppColors.accentGradient,
                  border: Border.all(color: AppColors.bgElevated, width: 2),
                ),
                child: const Icon(Icons.check_rounded,
                    color: Colors.white, size: 12),
              ),
            ),
        ]),
      );
}

/// A horizontally scrolling row of share targets.
class _TargetRow extends StatelessWidget {
  const _TargetRow({required this.children, this.loading = false});

  final List<Widget> children;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const SizedBox(
        height: _markSize + AppSpacing.x8 + AppSpacing.x4,
        child: Center(
          child: SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.x3, vertical: AppSpacing.x1),
      child: Row(
          crossAxisAlignment: CrossAxisAlignment.start, children: children),
    );
  }
}

class _ShareTarget extends StatelessWidget {
  const _ShareTarget(
      {super.key,
      required this.label,
      required this.mark,
      required this.onTap,
      this.semanticLabel});

  final String label;
  final Widget mark;
  final VoidCallback onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) => SizedBox(
        // Wider with large text, so app names stay whole (the row scrolls).
        width: MediaQuery.textScalerOf(context)
            .scale(_targetWidth)
            .clamp(_targetWidth, _targetWidth * 1.6),
        child: Semantics(
          button: true,
          label: semanticLabel ?? label,
          excludeSemantics: true,
          // The InkWell's own action is excluded with its label.
          onTap: onTap,
          child: InkWell(
            onTap: onTap,
            borderRadius: AppRadii.mdR,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.x2),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                mark,
                const SizedBox(height: AppSpacing.x2),
                Text(label,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.caption
                        .copyWith(color: AppColors.textSecondary)),
              ]),
            ),
          ),
        ),
      );
}

/// The app's own icon on Android, or a brand-coloured disc with a glyph.
class _AppMark extends StatelessWidget {
  const _AppMark(this.option);

  final ShareOption option;

  @override
  Widget build(BuildContext context) {
    final icon = option.icon;
    if (icon == null) return _BrandDisc(option.app);
    return ClipOval(
      child: Image.memory(icon,
          width: _markSize,
          height: _markSize,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          errorBuilder: (_, __, ___) => _BrandDisc(option.app)),
    );
  }
}

class _BrandDisc extends StatelessWidget {
  const _BrandDisc(this.app);

  final ShareApp app;

  // Brand colours of each app, only for these discs.
  static List<Color> _colors(ShareApp app) => switch (app) {
        ShareApp.messenger => const [Color(0xFF00B2FF), Color(0xFF006AFF)],
        ShareApp.facebook => const [Color(0xFF1877F2), Color(0xFF1877F2)],
        ShareApp.instagram => const [
            Color(0xFFFEDA75),
            Color(0xFFFA7E1E),
            Color(0xFFD62976),
            Color(0xFF962FBF),
            Color(0xFF4F5BD5),
          ],
        ShareApp.telegram => const [Color(0xFF37AEE2), Color(0xFF1E96C8)],
        ShareApp.viber => const [Color(0xFF7360F2), Color(0xFF665CAC)],
        ShareApp.whatsapp => const [Color(0xFF25D366), Color(0xFF128C7E)],
      };

  static IconData _glyph(ShareApp app) => switch (app) {
        ShareApp.messenger => Icons.messenger_rounded,
        ShareApp.facebook => Icons.facebook,
        ShareApp.instagram => Icons.camera_alt_outlined,
        ShareApp.telegram => Icons.telegram,
        ShareApp.viber => Icons.phone_in_talk_rounded,
        ShareApp.whatsapp => Icons.chat_rounded,
      };

  @override
  Widget build(BuildContext context) => Container(
        width: _markSize,
        height: _markSize,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.bottomLeft,
            end: Alignment.topRight,
            colors: _colors(app),
          ),
        ),
        child: Icon(_glyph(app), color: Colors.white, size: 28),
      );
}

class _ActionMark extends StatelessWidget {
  const _ActionMark(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
        width: _markSize,
        height: _markSize,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: AppColors.bgSurface,
        ),
        child: Icon(icon, color: AppColors.textPrimary, size: 26),
      );
}
