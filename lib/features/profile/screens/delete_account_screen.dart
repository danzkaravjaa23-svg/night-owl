import 'dart:async';
import '../../feed/services/story_drafts.dart';
import '../../auth/services/apple_auth_service.dart';
import '../../auth/services/apple_web_sdk.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/forgotten_account.dart';
import '../../../core/utils/auth_return.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/settings_rows.dart';
import '../../auth/providers/auth_provider.dart';
import '../services/account_deletion_service.dart';
import '../../../core/l10n/tr.dart';

class DeleteAccountScreen extends ConsumerStatefulWidget {
  const DeleteAccountScreen({super.key});

  @override
  ConsumerState<DeleteAccountScreen> createState() =>
      _DeleteAccountScreenState();
}

class _DeleteAccountScreenState extends ConsumerState<DeleteAccountScreen> {
  String? _owner;
  bool _restoring = true;
  late final AccountDeletionService _service;
  bool _acknowledged = false;
  bool _busy = false;
  bool _sending = false;
  bool _scopeChanged = false;
  bool _deleted = false;
  String? _message;
  int _epoch = 0;

  @override
  void initState() {
    super.initState();
    _service = ref.read(accountDeletionServiceProvider);
    _owner = ref.read(sessionUserIdProvider);
    _restore();
  }

  Future<void> _restore() async {
    final initial = _owner;
    try {
      await _service.restorePendingReceipts();
      if (!mounted) return;
      if (ref.read(sessionUserIdProvider) != initial) {
        setState(() {
          _scopeChanged = true;
          _restoring = false;
        });
        return;
      }
      setState(() {
        _owner = initial ?? _service.pendingOwnerId;
        _restoring = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _restoring = false;
          _message = error is AccountDeletionFailure
              ? error.message
              : tr('Сэргээх мэдээллийг ачаалж чадсангүй.');
        });
      }
    }
  }

  bool _active(int epoch) =>
      mounted &&
      !_scopeChanged &&
      epoch == _epoch &&
      (ref.read(sessionUserIdProvider) == _owner ||
          (ref.read(sessionUserIdProvider) == null &&
              _owner != null &&
              _service.hasPendingReceipt(_owner!)));

  Future<void> _delete() async {
    if (_busy || !_acknowledged || _owner == null || _scopeChanged) return;
    final epoch = _epoch;
    setState(() => _busy = true);
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
              title: Text(tr('Бүрмөсөн устгах уу?')),
              content: Text(
                  tr('Бүртгэл, холбоотой контент болон хувийн медиагаа устгана. Буцаах боломжгүй.')),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: Text(tr('Цуцлах'))),
                // Устгах баталгаа — dangerFill дээр цагаан (DS-03)
                FilledButton(
                    key: const ValueKey('delete-account-confirm'),
                    onPressed: () => Navigator.pop(dialogContext, true),
                    style: FilledButton.styleFrom(
                        backgroundColor: AppColors.dangerFill,
                        foregroundColor: Colors.white),
                    // Нарийн дэлгэц + том фонтод 2 мөр болоход ч төвдөө.
                    child: Text(tr('Бүрмөсөн устгах'),
                        textAlign: TextAlign.center)),
              ],
            ));
    if (!_active(epoch)) return;
    if (confirmed != true) {
      setState(() => _busy = false);
      return;
    }
    setState(() {
      _sending = true;
      _message = null;
    });
    await _send(epoch);
  }

  Future<void> _recover() async {
    if (_busy ||
        _scopeChanged ||
        _owner == null ||
        !_service.hasPendingReceipt(_owner!)) {
      return;
    }
    setState(() {
      _busy = true;
      _sending = true;
      _message = null;
    });
    await _send(_epoch);
  }

  Future<AppleDeletionProof> _authorizeApple(
      AppleDeletionChallenge challenge, int epoch) async {
    if (!challenge.web) return authorizeAppleDeletion(challenge);
    try {
      await ensureAppleWebSdk();
    } catch (_) {
      throw const AppleDeletionAuthorizationFailure(
          'apple_identity_unavailable');
    }
    if (!mounted || !_active(epoch)) {
      throw const AccountDeletionFailure('session_changed');
    }
    var authorizing = false;
    String? error;
    // A new click after the server challenge/SDK load preserves browser popup
    // activation. Reauthorization cannot silently replace the app login.
    final proof = await showDialog<AppleDeletionProof>(
        context: context,
        barrierDismissible: false,
        builder: (dialog) => StatefulBuilder(
            builder: (dialog, update) => PopScope(
                  canPop: !authorizing,
                  child: AlertDialog(
                    title: Text(tr('Apple холболтыг цуцлах')),
                    content: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(
                          tr('Устгал үргэлжлэхийн өмнө одоогийн Apple бүртгэлээ баталгаажуулна уу. Аппын нэвтрэх хаяг солигдохгүй.')),
                      if (error != null)
                        Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(error!)),
                    ]),
                    actions: [
                      TextButton(
                          onPressed:
                              authorizing ? null : () => Navigator.pop(dialog),
                          child: Text(tr('Цуцлах'))),
                      FilledButton(
                          onPressed: authorizing
                              ? null
                              : () async {
                                  if (!_active(epoch)) {
                                    Navigator.pop(dialog);
                                    return;
                                  }
                                  update(() {
                                    authorizing = true;
                                    error = null;
                                  });
                                  try {
                                    final result = await authorizeAppleDeletion(
                                        challenge,
                                        loadWebSdk: () async {});
                                    if (dialog.mounted) {
                                      Navigator.pop(dialog,
                                          _active(epoch) ? result : null);
                                    }
                                  } catch (failure) {
                                    if (dialog.mounted) {
                                      update(() {
                                        authorizing = false;
                                        error = AccountDeletionFailure(failure
                                                    is AppleDeletionAuthorizationFailure
                                                ? failure.code
                                                : 'apple_reauthorization_failed')
                                            .message;
                                      });
                                    }
                                  }
                                },
                          child: Text(authorizing
                              ? tr('Apple баталгаажуулж байна…')
                              : tr('Apple-ээр баталгаажуулах'))),
                    ],
                  ),
                )));
    if (proof == null) {
      throw const AppleDeletionAuthorizationFailure('apple_cancelled');
    }
    return proof;
  }

  Future<void> _send(int epoch) async {
    final service = _service;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await service.deleteOwnAccount(_owner!,
          appleReauthorize: (challenge) => _authorizeApple(challenge, epoch));
      // The drafts of stories are only on this phone.
      unawaited(ref
          .read(storyDraftsProvider)
          .clear(_owner!)
          .catchError((Object _) {}));
      unawaited(forgetAccount(deleted: _owner!));
      if (!_active(epoch)) return;
      setState(() {
        _deleted = true;
        _acknowledged = false;
        _message = null;
      });
      AuthReturn.leaving = true;
      final cleared = await service.clearDeletedSession(_owner!);
      // Opened from the settings, this page goes with the session: the word
      // that the account is gone has to outlive it.
      if (cleared) {
        messenger.showSnackBar(SnackBar(
            content: Text(tr('Таны бүртгэл устгагдлаа.')),
            duration: const Duration(seconds: 6)));
      }
      if (!mounted || _scopeChanged || epoch != _epoch) return;
      if (!cleared) {
        setState(() => _message =
            tr('Бүртгэл устсан. Нэвтрэх төлөвийг цэвэрлэхийн тулд аппыг дахин нээнэ үү.'));
      }
    } catch (error) {
      if (!_active(epoch)) return;
      setState(() {
        _acknowledged = false;
        _message = error is AccountDeletionFailure
            ? error.message
            : const AccountDeletionFailure('unknown').message;
      });
    } finally {
      AuthReturn.leaving = false;
      if (mounted && epoch == _epoch) {
        setState(() {
          _busy = false;
          _sending = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(sessionUserIdProvider, (previous, next) {
      if (next == _owner ||
          (_deleted && next == null) ||
          (next == null &&
              _owner != null &&
              _service.hasPendingReceipt(_owner!))) {
        return;
      }
      setState(() {
        _epoch++;
        _scopeChanged = true;
        _acknowledged = false;
        _busy = false;
        _sending = false;
        _message = null;
      });
    });
    final current = ref.watch(sessionUserIdProvider);
    final recovering = current == null &&
        _owner != null &&
        _service.hasPendingReceipt(_owner!);
    final changed = _scopeChanged ||
        (current != _owner && !(_deleted && current == null) && !recovering);
    final profile = !changed && !_deleted && _owner != null && current == _owner
        ? ref.watch(currentProfileProvider).valueOrNull
        : null;
    // DS-05: апп-ын token (AppColors, AppTextStyles, AppSpacing).
    final body = AppTextStyles.bodyMd
        .copyWith(color: AppColors.textSecondary, height: 1.5);
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        backgroundColor: AppColors.bgBase,
        appBar: AppHeader.title(
            title: tr('Бүртгэл устгах'),
            // Устгал явж байхад буцахгүй (PopScope ч мөн хаана)
            onBack: () {
              if (_busy) return;
              AppHeader.goBack(context,
                  fallbackLocation: _owner == null
                      ? AppRoutes.authLanding
                      : AppRoutes.settings);
            }),
        body: SafeArea(
            child: ListView(
                padding: const EdgeInsets.fromLTRB(AppSpacing.page,
                    AppSpacing.x3, AppSpacing.page, AppSpacing.x8),
                children: [
          if (_restoring) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: AppSpacing.x3),
            Text(tr('Өмнөх хүсэлтийн төлөвийг ачаалж байна…'),
                style: AppTextStyles.bodyMd),
          ] else if (changed) ...[
            Text(tr('Бүртгэл солигдлоо. Устгах хуудсыг дахин нээнэ үү.'),
                style: AppTextStyles.bodyMd),
          ] else if (_deleted) ...[
            Icon(Icons.check_circle_outline,
                size: 40, color: AppColors.success),
            const SizedBox(height: AppSpacing.x4),
            Text(tr('Бүртгэл устгагдлаа.'), style: AppTextStyles.title),
            if (_message != null) ...[
              const SizedBox(height: AppSpacing.x2),
              Text(_message!, style: body),
            ],
            const SizedBox(height: AppSpacing.x5),
            GradientButton(
                label: tr('Нэвтрэх хуудас'),
                onPressed:
                    _busy ? null : () => context.go(AppRoutes.authLanding)),
          ] else if (recovering) ...[
            Text(
                tr('Өмнөх устгах хүсэлтийн төлөвийг шалгана. Шинэ устгал эхлүүлэхгүй.'),
                style: body),
            if (_message != null)
              Padding(
                  padding:
                      const EdgeInsets.symmetric(vertical: AppSpacing.x4),
                  child: Semantics(
                      liveRegion: true, child: Text(_message!, style: body))),
            if (_sending) const LinearProgressIndicator(),
            FilledButton(
                key: const ValueKey('delete-account-recover'),
                onPressed: _busy ? null : _recover,
                child: Text(tr('Устгалын төлөвийг шалгах'))),
          ] else if (_owner == null) ...[
            Text(tr('Өөрийн бүртгэлийг устгахын тулд нэвтэрнэ үү.'),
                style: AppTextStyles.bodyMd),
            const SizedBox(height: AppSpacing.x4),
            GradientButton(
                label: tr('Нэвтрэх'),
                onPressed: () => context.go(Uri(
                        path: AppRoutes.authLanding,
                        queryParameters: {'next': AppRoutes.deleteAccount})
                    .toString())),
          ] else ...[
            // Аль бүртгэлийг устгаж буйг тод харуулна (settings kit).
            SettingsCard(children: [
              SettingsRow(
                  icon: AppIcons.profile,
                  title: profile == null
                      ? tr('Таны нэвтэрсэн бүртгэл')
                      : '@${profile.username}'),
            ]),
            const SizedBox(height: AppSpacing.x5),
            Text(
                tr('Бүртгэл болон түүнтэй холбоотой пост, story, богино видео, сэтгэгдэл, мессеж, хадгалсан газар, хувийн медиагаа бүрмөсөн устгах хүсэлт илгээнэ.'),
                style: body),
            const SizedBox(height: AppSpacing.x3),
            Text(
                tr('Устгасан мэдээллийг буцааж сэргээх боломжгүй. Бусдын өмнө татсан эсвэл хуулсан файлыг буцаан арилгах боломжгүй.'),
                style: body),
            const SizedBox(height: AppSpacing.x3),
            Text(
                tr('Зөвхөн сервер устгал дууссаныг баталсан үед амжилттай гэж мэдээлнэ. Сүлжээ тасарвал устгал үргэлжилсэн байж болно.'),
                style: body),
            const SizedBox(height: AppSpacing.x5),
            CheckboxListTile(
                key: const ValueKey('delete-account-ack'),
                contentPadding: EdgeInsets.zero,
                title: Text(
                    tr('Бүртгэлээ бүрмөсөн устгах үр дагаврыг ойлголоо')),
                value: _acknowledged,
                controlAffinity: ListTileControlAffinity.leading,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _acknowledged = value == true)),
            if (_sending) ...[
              const LinearProgressIndicator(),
              const SizedBox(height: AppSpacing.x3),
              Text(tr('Хүсэлт боловсруулж байна...'),
                  style: AppTextStyles.bodySm),
            ],
            if (_message != null) ...[
              const SizedBox(height: AppSpacing.x4),
              // Энэ төлөвт мессеж нь үргэлж алдаа — danger өнгө (DS-01)
              Semantics(
                  liveRegion: true,
                  child: Text(_message!,
                      style: AppTextStyles.bodyMd
                          .copyWith(color: AppColors.danger, height: 1.5))),
            ],
            const SizedBox(height: AppSpacing.x5),
            // Устгах үйлдэл — dangerFill дээр цагаан (DS-03)
            FilledButton.icon(
                key: const ValueKey('delete-account-submit'),
                style: FilledButton.styleFrom(
                    backgroundColor: AppColors.dangerFill,
                    foregroundColor: Colors.white),
                onPressed: _busy || !_acknowledged ? null : _delete,
                icon: const Icon(Icons.person_remove_outlined),
                label:
                    Text(tr('Бүртгэл устгах'), textAlign: TextAlign.center)),
          ],
        ])),
      ),
    );
  }
}
