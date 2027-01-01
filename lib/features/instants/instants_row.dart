import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_radii.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/utils/image_uploader.dart';
import '../../core/widgets/app_avatar.dart';
import '../../core/widgets/dark_system_ui.dart';
import '../../core/widgets/permission_hint.dart';
import 'instants_service.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/l10n/tr.dart';

/// Instants (Instagram-style) at the top of Messages: take a quick photo for
/// mutual followers, and open friends' photos once.
class InstantsRow extends ConsumerWidget {
  /// Test hooks: where the photo comes from.
  final Future<Uint8List?> Function()? takePhoto;
  final Future<Uint8List?> Function()? pickPhoto;

  /// Lays the bubbles out as cells of another rail (the Messages notes rail)
  /// instead of as a scrolling row of its own: they sit on the rail's bottom
  /// next to the note avatars.
  final bool inline;
  const InstantsRow(
      {super.key, this.takePhoto, this.pickPhoto, this.inline = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final opened = ref.watch(openedInstantIdsProvider);
    final senders = [
      for (final s in ref.watch(instantInboxProvider).valueOrNull ??
          const <InstantSender>[])
        if (s.instants.any((i) => !opened.contains(i.id)))
          InstantSender(
              userId: s.userId,
              username: s.username,
              avatarUrl: s.avatarUrl,
              instants: [
                for (final i in s.instants)
                  if (!opened.contains(i.id)) i
              ]),
    ];
    final mine = ref.watch(myInstantsProvider).valueOrNull;
    final opening = ref.watch(_openingProvider);
    // Grows with the user's text size so the names never clip.
    final labelHeight = MediaQuery.textScalerOf(context).scale(12) * 1.5;
    final cells = [
      _Bubble(
          key: const ValueKey('instant-camera'),
          label: tr('Яг Одоо'),
          semantics: tr('Яг Одоо зураг авах'),
          inline: inline,
          onTap: () => captureAndSendInstant(context, ref,
              takePhoto: takePhoto, pickPhoto: pickPhoto),
          child: Container(
              width: 64,
              height: 64,
              decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Color(0xFFFFC23D),
                        Color(0xFFFF2D55),
                        Color(0xFF8A3CFF)
                      ])),
              child: const Icon(Icons.camera_alt_rounded,
                  color: Colors.white, size: 28))),
      if (mine != null && mine.sent.isNotEmpty)
        _Bubble(
            key: const ValueKey('instant-mine'),
            label: tr('Таны зураг'),
            semantics:
                tr('Таны илгээсэн Яг Одоо, {0} хүн үзсэн', [mine.sent.first.views]),
            inline: inline,
            onTap: () => openMyInstants(context, ref, mine),
            child: _MyPicture(
                id: mine.sent.first.id, views: mine.sent.first.views)),
      for (final sender in senders)
        _Bubble(
            key: ValueKey('instant-from-${sender.userId}'),
            label: sender.username,
            semantics:
                tr('{0}-ийн {1} шинэ Яг Одоо', [sender.username, sender.instants.length]),
            inline: inline,
            onTap: () => openInstantsFrom(context, ref, sender),
            child: Stack(clipBehavior: Clip.none, children: [
              AppAvatar(
                  imageUrl: sender.avatarUrl,
                  initial: sender.username.isEmpty
                      ? '?'
                      : sender.username[0].toUpperCase(),
                  size: 64,
                  showRing: true),
              if (opening == sender.userId)
                const Positioned.fill(
                    child: CircularProgressIndicator(
                        strokeWidth: 3, color: Colors.white)),
              if (sender.instants.length > 1)
                Positioned(
                    right: -2,
                    bottom: -2,
                    child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                            color: const Color(0xFFFF2D55),
                            borderRadius: AppRadii.pillR,
                            border:
                                Border.all(color: AppColors.bgBase, width: 2)),
                        child: Text('${sender.instants.length}',
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w700)))),
            ])),
    ];
    if (inline) {
      return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: cells);
    }
    return SizedBox(
      height: 84 + labelHeight,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: cells,
      ),
    );
  }
}

/// My newest instant, round like the others, with how many have opened it.
class _MyPicture extends ConsumerWidget {
  final String id;
  final int views;
  const _MyPicture({required this.id, required this.views});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final photo = ref.watch(myInstantPhotoProvider(id)).valueOrNull;
    return Stack(clipBehavior: Clip.none, children: [
      ClipOval(
          child: SizedBox.square(
              dimension: 64,
              child: photo == null
                  ? ColoredBox(
                      color: AppColors.bgSurface,
                      child: Icon(Icons.photo_rounded,
                          color: AppColors.textTertiary))
                  : Image.memory(photo.bytes,
                      fit: BoxFit.cover,
                      cacheWidth: 192,
                      gaplessPlayback: true))),
      Positioned(
          right: -4,
          bottom: -2,
          child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                  color: AppColors.bgElevated,
                  borderRadius: AppRadii.pillR,
                  boxShadow: AppColors.shadowCard),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.visibility_rounded,
                    size: 12, color: AppColors.textSecondary),
                const SizedBox(width: AppSpacing.x1),
                Text('$views',
                    style: AppTextStyles.bodyXs
                        .copyWith(fontWeight: FontWeight.w700)),
              ]))),
    ]);
  }
}

class _Bubble extends StatelessWidget {
  final Widget child;
  final String label;
  final String semantics;
  final VoidCallback onTap;

  /// A cell of the notes rail: as tall as its content, 4 px above the name,
  /// the same metrics as a note cell so the avatars share one line.
  final bool inline;
  const _Bubble(
      {super.key,
      required this.child,
      required this.label,
      required this.semantics,
      required this.onTap,
      this.inline = false});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: semantics,
        excludeSemantics: true,
        child: InkWell(
          onTap: onTap,
          borderRadius: AppRadii.mdR,
          child: SizedBox(
            width: inline ? 84 : 76,
            child: Column(
                mainAxisSize: inline ? MainAxisSize.min : MainAxisSize.max,
                children: [
                  SizedBox(height: inline ? 0 : 6),
                  child,
                  SizedBox(height: inline ? 4 : 6),
                  Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodyXs.copyWith(
                          color: AppColors.textSecondary,
                          height: inline ? 1.2 : null)),
                ]),
          ),
        ),
      );
}

void _toast(ScaffoldMessengerState? messenger, String text) => messenger
  ?..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text)));

/// The sender whose photo is on its way: their picture shows it.
final _openingProvider = StateProvider<String?>((_) => null);

const _introSeen = 'instant_intro_seen';

/// What an instant is and where friends see it: shown before the first one,
/// and to someone nobody would receive it from. False when the person leaves
/// it there. Without an answer from the server nothing is asked.
Future<bool> _explainFirst(BuildContext context, MyInstants? mine) async {
  if (mine == null) return true;
  SharedPreferences? store;
  try {
    store = await SharedPreferences.getInstance();
  } catch (_) {}
  final seen = mine.sent.isNotEmpty || (store?.getBool(_introSeen) ?? false);
  if ((seen && mine.friends > 0) || !context.mounted) return context.mounted;
  final go = await showAppSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _Intro(friends: mine.friends));
  if (go == true) {
    try {
      await store?.setBool(_introSeen, true);
    } catch (_) {}
  }
  return go == true;
}

class _Intro extends StatelessWidget {
  final int friends;
  const _Intro({required this.friends});

  Widget _line(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 22, color: AppColors.accentText),
          const SizedBox(width: AppSpacing.x3),
          Expanded(
              child: Text(text,
                  style: AppTextStyles.bodyMd
                      .copyWith(color: AppColors.textPrimary, height: 1.35))),
        ]),
      );

  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(tr('Яг Одоо'), style: AppTextStyles.title),
                _line(
                    Icons.people_alt_rounded,
                    friends > 0
                        ? tr('Зураг тань таныг дагадаг, та ч дагадаг {0} найзад очно.', [friends])
                        : tr('Бие биеэ дагадаг найз одоогоор алга тул зураг хэнд ч очихгүй. Эхлээд найзуудаа дагаарай.')),
                _line(Icons.send_rounded,
                    tr('Найзууд тань Мессеж хуудасныхаа дээд эгнээнээс, "Яг Одоо" товчны хажуугаас харна.')),
                _line(Icons.timer_outlined,
                    tr('Нэг удаа нээгдээд алга болно. Нээгээгүй бол 24 цагийн дараа устна.')),
                const SizedBox(height: AppSpacing.x5),
                FilledButton(
                    key: const ValueKey('instant-intro-go'),
                    onPressed: () => Navigator.pop(context, friends > 0),
                    style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48)),
                    child: Text(friends > 0 ? tr('Камер нээх') : tr('Ойлголоо'))),
              ]),
        ),
      );
}

/// Camera -> preview, which sends it to mutual followers or goes back to the
/// camera.
Future<void> captureAndSendInstant(BuildContext context, WidgetRef ref,
    {Future<Uint8List?> Function()? takePhoto,
    Future<Uint8List?> Function()? pickPhoto}) async {
  final mine = ref.read(myInstantsProvider).valueOrNull;
  if (!await _explainFirst(context, mine) || !context.mounted) return;
  Uint8List? bytes;
  try {
    bytes = await (takePhoto ?? ImageUploader.pickBytesFromCamera)();
  } catch (_) {
    // No camera (simulator) or camera permission refused.
    if (!context.mounted) return;
    final useGallery = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr('Камер нээгдсэнгүй')),
        content: Text(
            tr('Тохиргооноос камерын зөвшөөрлөө шалгана уу. Эсвэл зургийн цомгоос сонгож болно.')),
        actions: [
          const PhoneSettingsButton(color: null),
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(tr('Болих'))),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(tr('Цомгоос сонгох'))),
        ],
      ),
    );
    if (useGallery != true) return;
    try {
      bytes = await (pickPhoto ?? ImageUploader.pickBytesFromGallery)();
    } catch (_) {
      bytes = null;
    }
  }
  if (bytes == null || !context.mounted) return;
  final photo = bytes;
  final again = await showAppSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.black,
    builder: (sheetContext) =>
        _SendPreview(bytes: photo, friends: mine?.friends),
  );
  if (again != true || !context.mounted) return;
  return captureAndSendInstant(context, ref,
      takePhoto: takePhoto, pickPhoto: pickPhoto);
}

/// The photo and what to do with it. It stays here until it has been sent.
/// Closes with true to take another one.
class _SendPreview extends ConsumerStatefulWidget {
  final Uint8List bytes;

  /// How many receive it; null when the server did not say.
  final int? friends;
  const _SendPreview({required this.bytes, this.friends});

  @override
  ConsumerState<_SendPreview> createState() => _SendPreviewState();
}

class _SendPreviewState extends ConsumerState<_SendPreview> {
  bool _sending = false;
  String? _error;

  Future<void> _send() async {
    // The sheet can be pulled down meanwhile: these outlive it.
    final messenger = ScaffoldMessenger.maybeOf(context);
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _sending = true;
      _error = null;
    });
    String? failed;
    var unsure = false;
    try {
      await container.read(instantsServiceProvider).send(widget.bytes);
      HapticFeedback.lightImpact();
      container.invalidate(myInstantsProvider);
    } on InstantSendException catch (e) {
      failed = e.message;
      unsure = e.unsure;
      // The row then shows whether it arrived.
      if (unsure) container.invalidate(myInstantsProvider);
    } catch (_) {
      failed = tr('Илгээж чадсангүй. Дахин оролдоно уу.');
    }
    if (mounted && sheetOpen(context)) {
      if (failed != null && !unsure) {
        return setState(() {
          _sending = false;
          _error = failed;
        });
      }
      Navigator.pop(context);
    }
    _toast(
        messenger,
        failed ??
            tr('Яг Одоо илгээгдлээ. Найзууд тань Мессеж хуудасныхаа дээд эгнээнээс харна.'));
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: !_sending,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            // It gives way: on a small phone with large text the buttons under
            // it would lie below the edge.
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.6),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadii.lg),
                  child: Image.memory(widget.bytes, fit: BoxFit.contain),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
                tr('{0} Мессеж хуудасныхаа дээд эгнээнээс нэг удаа харна. 24 цагийн дараа алга болно.', [widget.friends == null ? tr('Харилцан дагадаг найзууд тань') : tr('Харилцан дагадаг {0} найз тань', [widget.friends])]),
                textAlign: TextAlign.center,
                style: AppTextStyles.bodySm.copyWith(color: Colors.white70)),
            if (_error case final error?)
              Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.x2),
                  child: Text(error,
                      textAlign: TextAlign.center,
                      style: AppTextStyles.bodySm
                          .copyWith(color: AppColors.dangerDark))),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  onPressed:
                      _sending ? null : () => Navigator.pop(context, true),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white24),
                      minimumSize: const Size.fromHeight(46)),
                  child: Text(tr('Дахин авах')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  key: const ValueKey('instant-send'),
                  onPressed: _sending ? null : _send,
                  style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFFF2D55),
                      disabledForegroundColor: Colors.white70,
                      minimumSize: const Size.fromHeight(46)),
                  icon: _sending
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white70))
                      : const Icon(Icons.send_rounded, size: 18),
                  label: Text(_sending ? tr('Илгээж байна…') : tr('Илгээх')),
                ),
              ),
            ]),
          ]),
        ),
      ));
}

/// Opens a sender's instants one after another, then refreshes the inbox.
Future<void> openInstantsFrom(
    BuildContext context, WidgetRef ref, InstantSender sender) async {
  final service = ref.read(instantsServiceProvider);
  final opening = ref.read(_openingProvider.notifier);
  if (opening.state != null) return; // one is on its way already
  for (final preview in sender.instants) {
    InstantPhoto? photo;
    opening.state = sender.userId;
    try {
      photo = await service.open(preview.id);
    } catch (_) {
      // Left in the row: for a while the server gives it once more.
      if (context.mounted) {
        _toast(ScaffoldMessenger.maybeOf(context),
            tr('Зургийг нээж чадсангүй. Дахин оролдоно уу.'));
      }
      return;
    } finally {
      opening.state = null;
    }
    if (!context.mounted) return;
    if (photo == null) continue; // already opened or expired
    ref
        .read(openedInstantIdsProvider.notifier)
        .update((ids) => {...ids, preview.id});
    final next = await Navigator.of(context, rootNavigator: true).push<bool>(
      PageRouteBuilder<bool>(
        opaque: true,
        pageBuilder: (_, __, ___) =>
            InstantViewer(photo: photo!, sender: sender),
        transitionsBuilder: (_, a, __, child) =>
            FadeTransition(opacity: a, child: child),
      ),
    );
    if (next != true) break;
  }
  ref.invalidate(instantInboxProvider);
}

/// Shows my own instants, newest first, and how many have opened each.
Future<void> openMyInstants(
    BuildContext context, WidgetRef ref, MyInstants mine) async {
  for (final one in mine.sent) {
    final photo = await ref.read(myInstantPhotoProvider(one.id).future);
    if (!context.mounted) return;
    if (photo == null) {
      ref.invalidate(myInstantPhotoProvider(one.id));
      continue;
    }
    final next = await Navigator.of(context, rootNavigator: true).push<bool>(
      PageRouteBuilder<bool>(
        opaque: true,
        pageBuilder: (_, __, ___) => InstantViewer(
            photo: photo,
            sender: InstantSender(
                userId: photo.userId,
                username: tr('Таны зураг'),
                instants: const []),
            note: one.views == 0
                ? tr('одоогоор үзсэн хүн алга')
                : tr('{0} хүн үзсэн', [one.views])),
        transitionsBuilder: (_, a, __, child) =>
            FadeTransition(opacity: a, child: child),
      ),
    );
    if (next != true) break;
  }
  if (context.mounted) ref.invalidate(myInstantsProvider);
}

/// Full-screen, one-time view of an instant. Tap to go to the next one.
class InstantViewer extends StatelessWidget {
  final InstantPhoto photo;
  final InstantSender sender;

  /// What stands beside the time; that it is seen once when null.
  final String? note;
  const InstantViewer(
      {super.key,
      required this.photo,
      required this.sender,
      this.note});

  String _ago(DateTime at) {
    final d = DateTime.now().difference(at);
    if (d.inMinutes < 1) return tr('дөнгөж сая');
    if (d.inHours < 1) return tr('{0} мин өмнө', [d.inMinutes]);
    return tr('{0} цагийн өмнө', [d.inHours]);
  }

  @override
  Widget build(BuildContext context) => DarkSystemUi(
          child: Scaffold(
        backgroundColor: Colors.black,
        // A keyboard still on its way down must not push the picture up.
        resizeToAvoidBottomInset: false,
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.pop(context, true),
          child: Stack(fit: StackFit.expand, children: [
            Center(child: Image.memory(photo.bytes, fit: BoxFit.contain)),
            SafeArea(
              child: Container(
                alignment: Alignment.topCenter,
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 0),
                child: Row(children: [
                  AppAvatar(
                      imageUrl: sender.avatarUrl,
                      initial: sender.username.isEmpty
                          ? '?'
                          : sender.username[0].toUpperCase(),
                      size: 34),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(sender.username,
                            style: AppTextStyles.labelLg.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w700)),
                        Text(
                            '${_ago(photo.createdAt)} · ${note ?? tr('нэг удаа харагдана')}',
                            style: AppTextStyles.bodyXs
                                .copyWith(color: Colors.white70)),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: tr('Хаах'),
                    onPressed: () => Navigator.pop(context, false),
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ));
}
