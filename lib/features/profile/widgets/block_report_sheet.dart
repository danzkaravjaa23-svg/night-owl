import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../discovery/services/discovery_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/ask_words.dart';
import '../../feed/providers/comment_provider.dart';
import '../services/block_report_service.dart';
import '../services/report_submission_service.dart';
import '../../post/services/content_publication.dart';
import '../../auth/providers/auth_provider.dart';
import '../services/safety_controls.dart';
import 'mute_sheet.dart';
import '../../../core/l10n/tr.dart';

/// One choice in "Юунд мэдээлэх вэ?". The list follows Instagram's report
/// reasons, in Mongolian; [code] is what the server stores.
class ReportReason {
  final String code, title;
  final String? hint;
  const ReportReason(this.code, this.title, [this.hint]);
}

/// "I just don't like it": not sent to moderators; offers mute and block.
const dislikeReason =
    ReportReason('dislike', 'Надад зүгээр л таалагдахгүй байна');

const _accountReasons = [
  ReportReason('impersonation', 'Өөр хүний дүр эсгэж байна',
      'Миний, танил хүний эсвэл алдартай хүний нэрээр'),
  ReportReason('underage', 'Насанд хүрээгүй хүн байж магадгүй'),
];

const _contentReasons = [
  ReportReason('harassment', 'Дээрэлхэх эсвэл хүсээгүй харилцаа',
      'Доромжлох, айлгах, дахин дахин хүсээгүй мессеж бичих'),
  ReportReason(
      'self_harm', 'Амиа хорлох, өөрийгөө гэмтээх эсвэл хооллолтын эмгэг'),
  ReportReason('violence', 'Хүчирхийлэл эсвэл аюултай бүлэглэл',
      'Заналхийлэл, зодоон, терроризм, зохион байгуулалттай гэмт хэрэг'),
  ReportReason('hate', 'Үзэн ядалт эсвэл ялгаварлан гадуурхал',
      'Үндэс угсаа, шашин, хүйс, бэлгийн чиг баримжаагаар доромжлох'),
  ReportReason('exploitation', 'Мөлжлөг эсвэл хүн худалдаалах'),
  ReportReason('restricted_goods', 'Хориотой бараа зарах, сурталчлах',
      'Хар тамхи, зэвсэг, хууль бусаар архи тамхи худалдах'),
  ReportReason('nudity', 'Нүцгэн байдал эсвэл бэлгийн агуулга'),
  ReportReason('child_safety', 'Хүүхдэд хамаатай бэлгийн агуулга эсвэл аюул'),
  ReportReason('spam', 'Залилан, луйвар эсвэл спам'),
  ReportReason('false_info', 'Худал мэдээлэл'),
  ReportReason('ip', 'Оюуны өмчийн зөрчил', 'Зохиогчийн эрх, барааны тэмдэг'),
  ReportReason('other', 'Бусад##Other'),
];

/// The choices for a report about [targetType], in the order shown.
List<ReportReason> reportReasonsFor(String targetType) => [
      dislikeReason,
      if (targetType == 'user') ..._accountReasons,
      ..._contentReasons,
    ];

void _toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
}

void _blockChanged(BuildContext context) {
  final container = ProviderScope.containerOf(context, listen: false);
  container.read(socialVersionProvider.notifier).state++;
  container.invalidate(blockedIdsProvider);
}

Future<void> _blockWithConfirmation(BuildContext context,
    {required BlockMutationService service,
    required PublicationSession session,
    required String userId,
    required String username,
    VoidCallback? onBlocked}) async {
  try {
    session.check();
    final confirmed = await _confirmBlock(context, username);
    if (confirmed != true || !context.mounted) return;
    session.check();
    await service.setBlocked(session, userId, blocked: true);
    if (!context.mounted || !session.isCurrent) return;
    _blockChanged(context);
    _toast(context, tr('@{0} блоклогдлоо', [username]));
    onBlocked?.call();
  } catch (error) {
    if (context.mounted) {
      _toast(
          context,
          error is PublicationFailure
              ? error.message
              : tr('Блоклож чадсангүй. Дахин оролдоно уу.'));
    }
  }
}

/// The selected target is reviewed under the account that opened this form.
/// [authorId] and [authorName] (the person behind the content) let "Надад
/// зүгээр л таалагдахгүй байна" offer to mute or block them instead.
/// [note] goes to the moderator before what the person writes, for something
/// that leaves no trace to look at, such as a live. [onBlocked] runs when they
/// were blocked from here.
///
/// Sheet нь root navigator дээр (showAppSheet, DS-02): sheet-ийг зөвхөн
/// sheet-ийн context-оор хаана; toast нь [context]-оор, sheet хаагдсаны
/// дараа.
Future<void> showReportSheet(
  BuildContext context, {
  required String targetType,
  required String targetId,
  String? title,
  String? authorId,
  String? authorName,
  String? note,
  VoidCallback? onBlocked,
}) async {
  final sent = await showAppSheet<bool>(
    context: context,
    builder: (_) => _ReportForm(
        targetType: targetType,
        targetId: targetId,
        title: title,
        authorId: targetType == 'user' ? targetId : authorId,
        authorName: authorName,
        note: note,
        onBlocked: onBlocked),
  );
  if (sent == true && context.mounted) {
    _toast(context, tr('Мэдээлэл хүлээн авлаа. Модератор шалгана.'));
  }
}

class _ReportForm extends ConsumerStatefulWidget {
  final String targetType, targetId;
  final String? title, authorId, authorName, note;
  final VoidCallback? onBlocked;
  const _ReportForm(
      {required this.targetType,
      required this.targetId,
      this.title,
      this.authorId,
      this.authorName,
      this.note,
      this.onBlocked});
  @override
  ConsumerState<_ReportForm> createState() => _ReportFormState();
}

class _ReportFormState extends ConsumerState<_ReportForm> {
  late final ReportSubmissionService _service;
  late final PublicationSession _session;
  final _details = TextEditingController();
  String? _reason, _error;
  bool _busy = false, _stale = false;
  StreamSubscription<void>? _auth;
  @override
  void initState() {
    super.initState();
    _service = ref.read(reportSubmissionServiceProvider);
    _session = _service.captureSession();
    _auth = _service.sessionChanges.listen((_) {
      if (!_session.isCurrent) _invalidate();
    }, onError: (Object _) {}); // a failed renewal is no other account
  }

  @override
  void dispose() {
    _auth?.cancel();
    _session.close();
    _details.dispose();
    super.dispose();
  }

  void _invalidate() {
    if (!mounted || _stale) return;
    _details.clear();
    setState(() {
      _stale = true;
      _reason = null;
      _error =
          tr('Нэвтрэх хаяг өөрчлөгдсөн байна. Мэдээлэх цонхоо дахин нээнэ үү.');
    });
  }

  Future<void> _submit() async {
    if (_busy || _stale || _reason == null || _reason == dislikeReason.code) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _service.submit(_session,
          targetType: widget.targetType,
          targetId: widget.targetId,
          reason: _reason!,
          details: [widget.note ?? '', _details.text.trim()]
              .where((part) => part.isNotEmpty)
              .join('\n'));
      if (mounted && _session.isCurrent && sheetOpen(context)) {
        Navigator.pop(context, true);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error is PublicationFailure
            ? error.message
            : tr('Илгээж чадсангүй. Дахин оролдоно уу.'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_busy,
        child: Padding(
          padding:
              EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Sheet-ийн гарчиг (DS-02). Хаах товч илгээж байх үед
                      // идэвхгүй тул header-ийн өөрийн хаах товчийг биш
                      // trailing-ийг ашиглана.
                      AppSheetHeader(
                          title: _stale
                              ? tr('Юунд мэдээлэх вэ?')
                              : widget.title ?? tr('Юунд мэдээлэх вэ?'),
                          padding:
                              const EdgeInsets.only(bottom: AppSpacing.x2),
                          trailing: IconButton(
                              tooltip: tr('Хаах'),
                              onPressed:
                                  _busy ? null : () => Navigator.pop(context),
                              icon: Icon(AppIcons.close,
                                  color: AppColors.textSecondary))),
                      if (const {'message', 'group_message'}
                          .contains(widget.targetType))
                        Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                                tr('Зөвхөн сонгосон мессежийн агуулгыг модераторт илгээнэ. Ярианы бусад мессежийг нээхгүй.'))),
                      for (final reason
                          in reportReasonsFor(widget.targetType)) ...[
                        ListTile(
                            key: ValueKey('report-reason-${reason.code}'),
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(_reason == reason.code
                                ? Icons.radio_button_checked
                                : Icons.radio_button_off),
                            title: Text(tr(reason.title)),
                            subtitle:
                                reason.hint == null ? null : Text(tr(reason.hint!)),
                            onTap: _busy || _stale
                                ? null
                                : () => setState(() => _reason = reason.code)),
                        // Right under the choice, where the eye already is.
                        if (reason == dislikeReason &&
                            _reason == dislikeReason.code)
                          _DislikeChoices(
                              authorId: widget.authorId,
                              authorName: widget.authorName,
                              onBlocked: widget.onBlocked),
                      ],
                      if (_reason != dislikeReason.code) ...[
                        TextField(
                            controller: _details,
                            enabled: !_busy && !_stale,
                            maxLength: 2000,
                            minLines: 1,
                            maxLines: 4,
                            decoration: InputDecoration(
                                labelText: tr('Нэмэлт тайлбар (сонголтоор)'),
                                hintText: tr('Юу болсныг товч бичнэ үү'))),
                        if (_error != null)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Text(_error!,
                                  style: TextStyle(color: AppColors.danger))),
                        FilledButton.icon(
                            onPressed: _reason == null || _busy || _stale
                                ? null
                                : _submit,
                            icon: _busy
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2))
                                : const Icon(Icons.flag_outlined),
                            label: Text(
                                _busy ? tr('Илгээж байна…') : tr('Модераторт илгээх'))),
                      ],
                    ]),
              )),
        ),
      );
}

/// "Надад зүгээр л таалагдахгүй байна": Instagram does not send this to
/// moderators; it offers to stop seeing the person instead.
class _DislikeChoices extends StatelessWidget {
  final String? authorId, authorName;
  final VoidCallback? onBlocked;
  const _DislikeChoices({this.authorId, this.authorName, this.onBlocked});

  @override
  Widget build(BuildContext context) {
    final id = authorId, name = authorName ?? '';
    final me = ProviderScope.containerOf(context, listen: false)
        .read(sessionUserIdProvider);
    final canAct = id != null && id.isNotEmpty && id != me;
    return Padding(
      key: const ValueKey('report-dislike-choices'),
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
            canAct
                ? tr('Үүнийг модераторт илгээхгүй, хэнд ч мэдэгдэхгүй. '
                    'Харахыг хүсэхгүй бол:')
                : tr('Үүнийг модераторт илгээхгүй. Дүрэм зөрчсөн бол дээрээс '
                    'тохирох шалтгааныг сонгоно уу.'),
            style:
                AppTextStyles.bodySm.copyWith(color: AppColors.textSecondary)),
        if (canAct) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
              key: const ValueKey('report-dislike-mute'),
              onPressed: () {
                final root = Navigator.of(context).context;
                Navigator.pop(context);
                showMuteSheet(root,
                    userId: id, username: name.isEmpty ? tr('хэрэглэгч') : name);
              },
              icon: const Icon(Icons.volume_off_outlined),
              label: Text(
                  name.isEmpty ? tr('Дуугүй болгох') : tr('@{0}-г дуугүй болгох', [name]))),
          const SizedBox(height: 8),
          OutlinedButton.icon(
              key: const ValueKey('report-dislike-block'),
              style:
                  OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
              onPressed: () {
                final container =
                    ProviderScope.containerOf(context, listen: false);
                final service = container.read(blockMutationServiceProvider);
                final session = service.captureSession();
                final root = Navigator.of(context).context;
                Navigator.pop(context);
                _blockWithConfirmation(root,
                        service: service,
                        session: session,
                        userId: id,
                        username: name.isEmpty ? tr('хэрэглэгч') : name,
                        onBlocked: onBlocked)
                    .whenComplete(session.close);
              },
              icon: const Icon(Icons.block),
              label: Text(name.isEmpty ? tr('Блоклох') : tr('@{0}-г блоклох', [name]))),
        ],
      ]),
    );
  }
}

/// Хэрэглэгчийн "..." options sheet (Block + Report). [reportNote] is the
/// [showReportSheet] note of a report made from here.
Future<void> showUserOptionsSheet(
  BuildContext context, {
  required String userId,
  required String username,
  String? reportNote,
  VoidCallback? onBlocked,
}) async {
  final service = ProviderScope.containerOf(context, listen: false)
      .read(blockMutationServiceProvider);
  final session = service.captureSession();
  Future<void>? blockAction;
  try {
    // Өнгө, булан, drag handle, scroll/safe area-г showAppSheet + theme өгнө.
    await showAppSheet<void>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 4),
              ListTile(
                leading: Icon(Icons.block, color: AppColors.danger),
                title: Text(tr('@{0}-г блоклох', [username]),
                    style:
                        AppTextStyles.bodyMd.copyWith(color: AppColors.danger)),
                onTap: () {
                  if (blockAction != null) return;
                  Navigator.of(sheetCtx).pop();
                  blockAction = _blockWithConfirmation(context,
                      service: service,
                      session: session,
                      userId: userId,
                      username: username,
                      onBlocked: onBlocked);
                },
              ),
              ListTile(
                leading:
                    Icon(Icons.flag_outlined, color: AppColors.textSecondary),
                title: Text(tr('Мэдээлэх'), style: AppTextStyles.bodyMd),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  showReportSheet(context,
                      targetType: 'user',
                      targetId: userId,
                      authorName: username,
                      note: reportNote,
                      title: tr('@{0}-г юунд мэдээлэх вэ?', [username]),
                      // The page may be gone by the time they are blocked.
                      onBlocked: () {
                        if (context.mounted) onBlocked?.call();
                      });
                },
              ),
              Consumer(builder: (_, ref, __) {
                final mute = ref.watch(mutesProvider).valueOrNull?[userId];
                return ListTile(
                  key: const ValueKey('user-mute'),
                  leading: Icon(Icons.volume_off_outlined,
                      color: AppColors.textSecondary),
                  title: Text(tr('Дуугүй болгох'), style: AppTextStyles.bodyMd),
                  subtitle: Text(_muteSummary(mute)),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    showMuteSheet(context, userId: userId, username: username);
                  },
                );
              }),
              Consumer(builder: (_, ref, __) {
                final hidden = ref
                    .watch(storyHiddenProvider)
                    .valueOrNull
                    ?.contains(userId);
                return ListTile(
                  key: const ValueKey('user-hide-story'),
                  enabled: hidden != null,
                  leading: Icon(
                      hidden == true
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      color: AppColors.textSecondary),
                  title: Text(
                      hidden == true
                          ? tr('Story-гоо дахин харуулах')
                          : tr('Story-гоо энэ хүнээс нуух'),
                      style: AppTextStyles.bodyMd),
                  onTap: hidden == null
                      ? null
                      : () {
                          Navigator.of(sheetCtx).pop();
                          setStoryHiddenFrom(context,
                              userId: userId,
                              username: username,
                              hidden: !hidden);
                        },
                );
              }),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
    await blockAction;
  } finally {
    session.close();
  }
}

/// Постын "..." options sheet.
/// Өөрийн пост (isOwn) бол Delete, бусдынх бол Report + Block.
Future<void> showPostOptionsSheet(
  BuildContext context, {
  required String postId,
  required String authorId,
  required String authorUsername,
  bool isOwn = false,
  String? currentCaption,
  VoidCallback? onBlocked,
  VoidCallback? onHide,
  Future<bool> Function()? onDelete,
  Future<void> Function(String)? onEditCaption,
}) async {
  final service = ProviderScope.containerOf(context, listen: false)
      .read(blockMutationServiceProvider);
  final session = service.captureSession();
  Future<void>? blockAction;
  try {
    // Өнгө, булан, drag handle, scroll/safe area-г showAppSheet + theme өгнө.
    await showAppSheet<void>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 4),

              // ── Өөрийн пост: Тайлбар засах + Delete ──
              if (isOwn) ...[
                if (onEditCaption != null)
                  ListTile(
                    leading: Icon(Icons.edit_outlined,
                        color: AppColors.textSecondary),
                    title: Text(tr('Тайлбар засах'), style: AppTextStyles.bodyMd),
                    onTap: () async {
                      Navigator.of(sheetCtx).pop();
                      final text = await askWords(context,
                          title: tr('Тайлбар засах'),
                          initial: currentCaption ?? '',
                          maxLength: 300,
                          hint: tr('Тайлбар...'));
                      if (text != null) {
                        try {
                          await onEditCaption(text);
                        } catch (_) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                    content: Text(
                                        tr('Хадгалж чадсангүй. Дахин оролдоно уу.'))));
                          }
                        }
                      }
                    },
                  ),
                Consumer(builder: (_, ref, __) {
                  final off = ref
                      .watch(commentRulesProvider(postId))
                      .valueOrNull
                      ?.off;
                  return ListTile(
                    key: const ValueKey('post-comments-off'),
                    enabled: off != null,
                    leading: Icon(
                        off == true
                            ? Icons.mode_comment_outlined
                            : Icons.comments_disabled_outlined,
                        color: AppColors.textSecondary),
                    title: Text(
                        off == true
                            ? tr('Сэтгэгдлийг нээх')
                            : tr('Сэтгэгдлийг хаах'),
                        style: AppTextStyles.bodyMd),
                    onTap: off == null
                        ? null
                        : () async {
                            final container =
                                ProviderScope.containerOf(context, listen: false);
                            Navigator.of(sheetCtx).pop();
                            final saved = await CommentService.setRules(
                                postId, {'comments_off': !off});
                            if (saved) {
                              container.invalidate(commentRulesProvider(postId));
                            }
                            if (context.mounted) {
                              _toast(
                                  context,
                                  !saved
                                      ? tr('Хадгалж чадсангүй. Дахин оролдоно уу.')
                                      : off
                                          ? tr('Сэтгэгдлийг нээлээ')
                                          : tr('Сэтгэгдлийг хаалаа'));
                            }
                          },
                  );
                }),
                ListTile(
                  leading: Icon(Icons.delete_outline, color: AppColors.danger),
                  title: Text(tr('Постыг устгах'),
                      style: AppTextStyles.bodyMd
                          .copyWith(color: AppColors.danger)),
                  onTap: () async {
                    Navigator.of(sheetCtx).pop();
                    final ok = await _confirmDeletePost(context);
                    if (ok != true) return;
                    final deleted = await onDelete?.call() ?? false;
                    if (context.mounted) {
                      _toast(
                          context,
                          deleted
                              ? tr('Пост устгагдлаа')
                              : tr('Устгаж чадсангүй. Дахин оролдоно уу.'));
                    }
                  },
                ),
                const SizedBox(height: 12),
              ] else ...[
                if (onHide != null)
                  ListTile(
                    key: const ValueKey('post-hide'),
                    leading: Icon(Icons.not_interested_rounded,
                        color: AppColors.textSecondary),
                    title:
                        Text(tr('Сонирхолгүй'), style: AppTextStyles.bodyMd),
                    subtitle: Text(tr('Энэ постыг feed-д дахиж харуулахгүй')),
                    onTap: () {
                      Navigator.of(sheetCtx).pop();
                      onHide();
                    },
                  ),
                ListTile(
                  leading:
                      Icon(Icons.flag_outlined, color: AppColors.textSecondary),
                  title: Text(tr('Постыг мэдээлэх'), style: AppTextStyles.bodyMd),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    showReportSheet(context,
                        targetType: 'post',
                        targetId: postId,
                        authorId: authorId,
                        authorName: authorUsername,
                        onBlocked: () {
                          if (context.mounted) onBlocked?.call();
                        });
                  },
                ),
                ListTile(
                  key: const ValueKey('post-mute-author'),
                  leading: Icon(Icons.volume_off_outlined,
                      color: AppColors.textSecondary),
                  title: Text(tr('@{0}-г дуугүй болгох', [authorUsername]),
                      style: AppTextStyles.bodyMd),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    showMuteSheet(context,
                        userId: authorId, username: authorUsername);
                  },
                ),
                ListTile(
                  leading: Icon(Icons.block, color: AppColors.danger),
                  title: Text(tr('@{0}-г блоклох', [authorUsername]),
                      style: AppTextStyles.bodyMd
                          .copyWith(color: AppColors.danger)),
                  onTap: () {
                    if (blockAction != null) return;
                    Navigator.of(sheetCtx).pop();
                    blockAction = _blockWithConfirmation(context,
                        service: service,
                        session: session,
                        userId: authorId,
                        username: authorUsername,
                        onBlocked: onBlocked);
                  },
                ),
                const SizedBox(height: 12),
              ],
            ],
          ),
        ),
      ),
    );
    await blockAction;
  } finally {
    session.close();
  }
}

String _muteSummary(MuteState? mute) => switch (mute) {
      MuteState(posts: true, stories: true) => tr('Нийтлэл, story дуугүй'),
      MuteState(posts: true) => tr('Нийтлэл дуугүй'),
      MuteState(stories: true) => tr('Story дуугүй'),
      _ => tr('Нийтлэл эсвэл story-г нь feed-ээс нуух'),
    };

Future<bool?> _confirmDeletePost(BuildContext context) {
  return showDialog<bool>(
    context: context,
    builder: (dCtx) => AlertDialog(
      backgroundColor: AppColors.bgElevated,
      title: Text(tr('Постыг устгах уу?')),
      content: Text(tr('Энэ постыг бүрмөсөн устгана. Буцаах боломжгүй.'),
          style: AppTextStyles.bodySm
              .copyWith(color: AppColors.textSecondary, height: 1.5)),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(dCtx).pop(false),
            child: Text(tr('Болих'),
                style: AppTextStyles.bodyMd
                    .copyWith(color: AppColors.textSecondary))),
        // Устгах баталгаа — dangerFill дээр цагаан (DS-03)
        FilledButton(
            onPressed: () => Navigator.of(dCtx).pop(true),
            style: FilledButton.styleFrom(
                backgroundColor: AppColors.dangerFill,
                foregroundColor: Colors.white),
            child: Text(tr('Устгах'))),
      ],
    ),
  );
}

Future<bool?> _confirmBlock(BuildContext context, String username) {
  return showDialog<bool>(
    context: context,
    builder: (dCtx) => AlertDialog(
      // Large text on a small phone is higher than the screen.
      scrollable: true,
      backgroundColor: AppColors.bgElevated,
      title: Text(tr('@{0}-г блоклох уу?', [username])),
      content: Text(
          tr('Түүний постууд таны feed-д харагдахгүй болно. Хуучин чатаа та уншиж болно, харин бие биедээ бичих, залгах боломжгүй.'),
          style: AppTextStyles.bodySm
              .copyWith(color: AppColors.textSecondary, height: 1.5)),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(dCtx).pop(false),
            child: Text(tr('Болих'),
                style: AppTextStyles.bodyMd
                    .copyWith(color: AppColors.textSecondary))),
        // Блоклох баталгаа — dangerFill дээр цагаан (DS-03)
        FilledButton(
            onPressed: () => Navigator.of(dCtx).pop(true),
            style: FilledButton.styleFrom(
                backgroundColor: AppColors.dangerFill,
                foregroundColor: Colors.white),
            child: Text(tr('Блоклох'))),
      ],
    ),
  );
}
