import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/app_colors.dart';
import '../theme/app_icons.dart';
import '../theme/app_radii.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';
import '../widgets/app_sheet.dart';
import 'app_share.dart';

export 'app_share.dart' show ShareContent;

const shareCopiedText = 'Холбоос хуулагдлаа';
String shareCopyFailedText(String link) => 'Хуулж чадсангүй — $link';

/// The share sheet: the apps the link can go to directly (Messenger,
/// Facebook, Instagram, Telegram, ...), then "Холбоос хуулах" and "Бусад"
/// (the phone's own share sheet). Messages appear after the sheet closes,
/// on [context]'s ScaffoldMessenger.
///
/// [wrap] lets a screen wrap the sheet, e.g. reels set the navigation bar
/// style around their sheets.
Future<void> showShareSheet(BuildContext context, ShareContent content,
    {Widget Function(BuildContext sheetContext, Widget sheet)? wrap}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return showAppSheet<void>(
    context: context,
    builder: (sheetContext) {
      final sheet = ShareSheet(content: content, messenger: messenger);
      return wrap == null ? sheet : wrap(sheetContext, sheet);
    },
  );
}

class ShareSheet extends ConsumerStatefulWidget {
  const ShareSheet({super.key, required this.content, this.messenger});

  final ShareContent content;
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
  void _send(ShareOption option) {
    final share = _share;
    final content = widget.content;
    final messenger = widget.messenger;
    final opened = share.send(option, content);
    final copyToo = share.copiesToo(option);
    Navigator.of(context).pop();
    unawaited(
        _fallback(share, opened, content.url, messenger, copyToo: copyToo));
  }

  void _system() {
    final share = _share;
    final content = widget.content;
    final messenger = widget.messenger;
    final opened = share.system(content);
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
                title: 'Хуваалцах',
                subtitle: widget.content.title,
                showClose: true),
            if (options == null)
              const _TargetRow(loading: true, children: [])
            else if (options.isNotEmpty)
              _TargetRow(children: [
                for (final option in options)
                  _ShareTarget(
                    key: ValueKey('share-${option.app.name}'),
                    label: option.app.label,
                    mark: _AppMark(option),
                    onTap: () => _send(option),
                  ),
              ]),
            _TargetRow(children: [
              _ShareTarget(
                key: const ValueKey('share-copy'),
                label: 'Холбоос хуулах',
                mark: const _ActionMark(AppIcons.link),
                onTap: _copy,
              ),
              if (_share.systemShareAvailable)
                _ShareTarget(
                  key: const ValueKey('share-system'),
                  label: 'Бусад',
                  mark: const _ActionMark(AppIcons.more),
                  onTap: _system,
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
      required this.onTap});

  final String label;
  final Widget mark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
        // Wider with large text, so app names stay whole (the row scrolls).
        width: MediaQuery.textScalerOf(context)
            .scale(_targetWidth)
            .clamp(_targetWidth, _targetWidth * 1.6),
        child: Semantics(
          button: true,
          label: label,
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
          border: Border.all(color: AppColors.hairline),
        ),
        child: Icon(icon, color: AppColors.textPrimary, size: 26),
      );
}
