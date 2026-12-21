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
import 'instants_service.dart';
import '../../core/widgets/app_sheet.dart';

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
    // Grows with the user's text size so the names never clip.
    final labelHeight = MediaQuery.textScalerOf(context).scale(12) * 1.5;
    final cells = [
      _Bubble(
          key: const ValueKey('instant-camera'),
          label: 'Яг Одоо',
          semantics: 'Яг Одоо зураг авах',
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
            label: 'Таны зураг',
            semantics:
                'Таны илгээсэн Яг Одоо, ${mine.sent.first.views} хүн үзсэн',
            inline: inline,
            onTap: () => openMyInstants(context, ref, mine),
            child: _MyPicture(
                id: mine.sent.first.id, views: mine.sent.first.views)),
      for (final sender in senders)
        _Bubble(
            key: ValueKey('instant-from-${sender.userId}'),
            label: sender.username,
            semantics:
                '${sender.username}-ийн ${sender.instants.length} шинэ Яг Одоо',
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

void _toast(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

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
                Text('Яг Одоо', style: AppTextStyles.title),
                _line(
                    Icons.people_alt_rounded,
                    friends > 0
                        ? 'Зураг тань таныг дагадаг, та ч дагадаг $friends найзад очно.'
                        : 'Бие биеэ дагадаг найз одоогоор алга тул зураг хэнд ч очихгүй. Эхлээд найзуудаа дагаарай.'),
                _line(Icons.send_rounded,
                    'Найзууд тань Мессеж хуудасныхаа дээд эгнээнээс, "Яг Одоо" товчны хажуугаас харна.'),
                _line(Icons.timer_outlined,
                    'Нэг удаа нээгдээд алга болно. Нээгээгүй бол 24 цагийн дараа устна.'),
                const SizedBox(height: AppSpacing.x5),
                FilledButton(
                    key: const ValueKey('instant-intro-go'),
                    onPressed: () => Navigator.pop(context, friends > 0),
                    style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48)),
                    child: Text(friends > 0 ? 'Камер нээх' : 'Ойлголоо')),
              ]),
        ),
      );
}

/// Camera -> preview -> send to mutual followers.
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
        title: const Text('Камер нээгдсэнгүй'),
        content: const Text(
            'Тохиргооноос камерын зөвшөөрлөө шалгана уу. Эсвэл зургийн цомгоос сонгож болно.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Болих')),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Цомгоос сонгох')),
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
  final send = await showAppSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.black,
    builder: (sheetContext) =>
        _SendPreview(bytes: photo, friends: mine?.friends),
  );
  if (send != true || !context.mounted) return;
  try {
    await ref.read(instantsServiceProvider).send(photo);
    HapticFeedback.lightImpact();
    if (context.mounted) {
      ref.invalidate(myInstantsProvider);
      _toast(context,
          'Яг Одоо илгээгдлээ. Найзууд тань Мессеж хуудасныхаа дээд эгнээнээс харна.');
    }
  } on InstantSendException catch (e) {
    if (context.mounted) _toast(context, e.message);
  } catch (_) {
    if (context.mounted) {
      _toast(context, 'Илгээж чадсангүй. Дахин оролдоно уу.');
    }
  }
}

class _SendPreview extends StatelessWidget {
  final Uint8List bytes;

  /// How many receive it; null when the server did not say.
  final int? friends;
  const _SendPreview({required this.bytes, this.friends});

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.6),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadii.lg),
                child: Image.memory(bytes, fit: BoxFit.contain),
              ),
            ),
            const SizedBox(height: 14),
            Text(
                '${friends == null ? 'Харилцан дагадаг найзууд тань' : 'Харилцан дагадаг $friends найз тань'} Мессеж хуудасныхаа дээд эгнээнээс нэг удаа харна. 24 цагийн дараа алга болно.',
                textAlign: TextAlign.center,
                style: AppTextStyles.bodySm.copyWith(color: Colors.white70)),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context, false),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white24),
                      minimumSize: const Size.fromHeight(46)),
                  child: const Text('Дахин авах'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  key: const ValueKey('instant-send'),
                  onPressed: () => Navigator.pop(context, true),
                  style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFFF2D55),
                      minimumSize: const Size.fromHeight(46)),
                  icon: const Icon(Icons.send_rounded, size: 18),
                  label: const Text('Илгээх'),
                ),
              ),
            ]),
          ]),
        ),
      );
}

/// Opens a sender's instants one after another, then refreshes the inbox.
Future<void> openInstantsFrom(
    BuildContext context, WidgetRef ref, InstantSender sender) async {
  final service = ref.read(instantsServiceProvider);
  for (final preview in sender.instants) {
    InstantPhoto? photo;
    try {
      photo = await service.open(preview.id);
    } catch (_) {
      photo = null;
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
                username: 'Таны зураг',
                instants: const []),
            note: one.views == 0
                ? 'одоогоор үзсэн хүн алга'
                : '${one.views} хүн үзсэн'),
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

  /// What stands beside the time.
  final String note;
  const InstantViewer(
      {super.key,
      required this.photo,
      required this.sender,
      this.note = 'нэг удаа харагдана'});

  String _ago(DateTime at) {
    final d = DateTime.now().difference(at);
    if (d.inMinutes < 1) return 'дөнгөж сая';
    if (d.inHours < 1) return '${d.inMinutes} мин өмнө';
    return '${d.inHours} цагийн өмнө';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.pop(context, true),
          child: Stack(fit: StackFit.expand, children: [
            Center(child: Image.memory(photo.bytes, fit: BoxFit.contain)),
            SafeArea(
              child: Padding(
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
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(sender.username,
                            style: AppTextStyles.labelLg.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w700)),
                        Text('${_ago(photo.createdAt)} · $note',
                            style: AppTextStyles.bodyXs
                                .copyWith(color: Colors.white70)),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Хаах',
                    onPressed: () => Navigator.pop(context, false),
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      );
}
