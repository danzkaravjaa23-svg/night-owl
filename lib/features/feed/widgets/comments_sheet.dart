import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/services/supabase_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/content_review_notice.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../models/comment.dart';
import '../../../models/user_profile.dart';
import '../../auth/providers/auth_provider.dart';
import '../../profile/widgets/block_report_sheet.dart';
import '../providers/comment_provider.dart';
import '../providers/feed_provider.dart' show syncFeedComments;
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/ask_words.dart';
import 'likers_sheet.dart';
import 'tag_suggestions.dart';
import 'quick_emoji.dart';
import 'tagged_text.dart';
import '../../../core/l10n/tr.dart';

/// Instagram-style comments sheet: the list and the input in one place.
/// It opens for reading: the keyboard comes up only when the person taps the
/// input or "Хариулах" (testers found it rising on every tap in the feed).
/// [myPost]: I may delete what others wrote.
/// [onCount]: how many comments more, or fewer, the post has from now on.
Future<void> showCommentsSheet(BuildContext context, String postId,
    {bool focusInput = false,
    bool myPost = false,
    void Function(int by)? onCount}) {
  return showAppSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppColors.bgElevated,
    showDragHandle: true,
    builder: (_) => CommentsSheet(
        postId: postId,
        focusInput: focusInput,
        myPost: myPost,
        onCount: onCount),
  );
}

/// Asks before my [comment] is deleted, here and on the post page.
Future<bool> confirmDeleteComment(
    BuildContext context, Comment comment) async {
  final body = comment.body;
  // Дэвсгэр, булан, ганц бариулыг theme өгнө.
  final confirmed = await showAppSheet<bool>(
    context: context,
    builder: (sheetContext) => SafeArea(
      top: false,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        AppSheetHeader(
          title: tr('Сэтгэгдэл устгах уу?'),
          subtitle:
              '"${body.length > 60 ? '${body.substring(0, 60)}…' : body}"',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Row(children: [
            Expanded(
              child: OutlineButton(
                label: tr('Болих'),
                onPressed: () => Navigator.of(sheetContext).pop(),
              ),
            ),
            const SizedBox(width: AppSpacing.x3),
            Expanded(
              // Устгах баталгаажуулалт: dangerFill дээр цагаан бичиг,
              // хажуугийн OutlineButton-той ижил 52px өндөр.
              child: FilledButton(
                onPressed: () => Navigator.of(sheetContext).pop(true),
                style: FilledButton.styleFrom(
                    backgroundColor: AppColors.dangerFill,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(52)),
                child: Text(tr('Устгах')),
              ),
            ),
          ]),
        ),
      ]),
    ),
  );
  return confirmed == true;
}

/// What a comment's "···", or a long press on it, offers. Under every row the
/// words stood in the way of what people wrote.
typedef CommentOption = (IconData icon, String label, VoidCallback act);

List<CommentOption> commentOptions(
        {required bool pinned,
        VoidCallback? onPin,
        VoidCallback? onEdit,
        VoidCallback? onDelete,
        VoidCallback? onReport}) =>
    [
      if (onPin != null)
        (
          Icons.push_pin_outlined,
          pinned ? tr('Бэхэлснийг болих') : tr('Бэхлэх'),
          onPin
        ),
      if (onEdit != null) (Icons.edit_outlined, tr('Засах'), onEdit),
      if (onReport != null) (Icons.flag_outlined, tr('Мэдээлэх'), onReport),
      if (onDelete != null)
        (Icons.delete_outline_rounded, tr('Устгах'), onDelete),
    ];

Future<void> showCommentOptions(
    BuildContext context, List<CommentOption> options) async {
  HapticFeedback.selectionClick();
  final act = await showAppSheet<VoidCallback>(
    context: context,
    builder: (sheet) => SafeArea(
      top: false,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        for (final (icon, label, act) in options)
          ListTile(
              leading: Icon(icon, color: AppColors.textPrimary),
              title: Text(label),
              onTap: () => Navigator.of(sheet).pop(act)),
      ]),
    ),
  );
  act?.call();
}

/// The "···" beside "Хариулах".
class CommentMore extends StatelessWidget {
  final VoidCallback onTap;
  const CommentMore({super.key, required this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: tr('Бусад үйлдэл'),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
              width: 44,
              height: 44,
              child: Icon(Icons.more_horiz_rounded,
                  size: 16, color: AppColors.textSecondary)),
        ),
      );
}

/// My comment [c] in a window to correct it. What went wrong, if it did.
Future<String?> editComment(BuildContext context, Comment c) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final words = await askWords(context,
      title: tr('Сэтгэгдэл засах'), initial: c.body, maxLength: 500);
  if (words == null || words.trim().isEmpty || words.trim() == c.body) {
    return null;
  }
  final error = await CommentService.editComment(c.id, words);
  if (error == null) container.invalidate(commentsProvider(c.postId));
  return error;
}

/// Keeps [c] on top of my post's comments, or lets it go.
Future<String?> pinComment(
    BuildContext context, Comment c, {required bool pinned}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final ok = await CommentService.setRules(
      c.postId, {'pinned_comment': pinned ? c.id : null});
  if (ok) container.invalidate(commentRulesProvider(c.postId));
  return ok ? null : tr('Хадгалж чадсангүй. Дахин оролдоно уу.');
}

/// Said in place of the field while the author keeps the comments closed.
class CommentsClosed extends StatelessWidget {
  const CommentsClosed({super.key});

  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.x4),
          child: Text(tr('Энэ постын сэтгэгдлийг хаасан байна'),
              textAlign: TextAlign.center,
              style: AppTextStyles.bodySm
                  .copyWith(color: AppColors.textSecondary)),
        ),
      );
}

/// The comments while they come: a few of their rows.
class CommentsSkeleton extends StatelessWidget {
  const CommentsSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    Widget bar(double width) => Container(
        width: width,
        height: 10,
        decoration: BoxDecoration(
            color: AppColors.bgSurface, borderRadius: AppRadii.pillR));
    return Semantics(
      label: tr('Сэтгэгдэл ачаалж байна'),
      liveRegion: true,
      child: SkeletonPulse(
        child: Column(children: [
          for (final width in const [170.0, 120.0, 150.0])
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(children: [
                Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                        color: AppColors.bgSurface, shape: BoxShape.circle)),
                const SizedBox(width: 12),
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  bar(80),
                  const SizedBox(height: 8),
                  bar(width),
                ]),
              ]),
            ),
        ]),
      ),
    );
  }
}

/// Over the comment that stays on top.
class PinnedCommentLabel extends StatelessWidget {
  const PinnedCommentLabel({super.key});

  @override
  Widget build(BuildContext context) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.push_pin_rounded, size: 12, color: AppColors.textTertiary),
        const SizedBox(width: AppSpacing.x1),
        Text(tr('Бэхэлсэн'),
            style:
                AppTextStyles.bodyXs.copyWith(color: AppColors.textTertiary)),
      ]);
}

class CommentsSheet extends ConsumerStatefulWidget {
  final String postId;
  final bool focusInput, myPost;
  final void Function(int by)? onCount;
  const CommentsSheet(
      {super.key,
      required this.postId,
      this.focusInput = false,
      this.myPost = false,
      this.onCount});

  @override
  ConsumerState<CommentsSheet> createState() => _CommentsSheetState();
}

class _CommentsSheetState extends ConsumerState<CommentsSheet> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final Map<String, bool> _likedOverride = {};
  Comment? _replyTo;
  bool _sending = false;

  /// What the sheet has to say about the last send. A SnackBar would be
  /// painted under this sheet (it is on the root navigator), so it is shown
  /// above the input instead, until the person types again.
  ({String text, bool failed})? _notice;

  void _say(String text, {bool failed = false}) =>
      setState(() => _notice = (text: text, failed: failed));

  void _clearNotice() {
    if (_notice != null && mounted) setState(() => _notice = null);
  }

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onTyped);
    if (widget.focusInput) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  String _typed = '';

  /// The notice goes away with the next thing typed, not when the field is
  /// only cleared after a send.
  void _onTyped() {
    final text = _ctrl.text;
    if (text == _typed) return;
    final wrote = text.isNotEmpty;
    _typed = text;
    if (wrote && !_sending) _clearNotice();
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onTyped);
    _ctrl.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _sending) return;
    if (SupabaseService.currentUser == null) {
      _say(tr('Нэвтэрнэ үү'), failed: true);
      return;
    }
    setState(() {
      _sending = true;
      _notice = null;
    });
    final parentId =
        _replyTo == null ? null : (_replyTo!.parentId ?? _replyTo!.id);
    // The numbers change also when this is closed before the answer.
    final container = ProviderScope.containerOf(context, listen: false);
    final postId = widget.postId;
    final onCount = widget.onCount;
    final result = await CommentService.addComment(
        postId: postId, body: text, parentId: parentId);
    if (result.status == 'approved') {
      syncFeedComments(container, postId, 1);
      onCount?.call(1);
    }
    if (!mounted) return;
    setState(() => _sending = false);
    if (result.error != null) {
      _say(result.error!, failed: true);
      return;
    }
    _ctrl.clear();
    setState(() => _replyTo = null);
    // Without the live channel nobody tells the list what I wrote.
    if (ref.read(commentsProvider(postId)).hasError) {
      ref.invalidate(commentsProvider(postId));
    }
    HapticFeedback.lightImpact();
    if (result.status != 'approved') {
      _say(publicationFeedback(SavedContentKind.comment, result.status));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _toggleLike(Comment c) async {
    final was = _likedOverride[c.id] ?? c.isLikedByMe;
    setState(() => _likedOverride[c.id] = !was);
    HapticFeedback.selectionClick();
    final err = await CommentService.toggleLike(c.id, was);
    if (err != null && mounted) setState(() => _likedOverride[c.id] = was);
  }

  /// Who liked [c].
  Future<void> _openLikers(Comment c) async {
    final person = await showLikersSheet(context, LikeTarget.comment, c.id);
    if (person != null && mounted) _openPerson(person);
  }

  /// A person's profile opens in place of this sheet.
  void _openPerson(String id) {
    final router = GoRouter.maybeOf(context);
    if (router == null) return;
    Navigator.of(context).pop();
    router.push('/creator/$id');
  }

  Future<void> _delete(Comment c) async {
    if (!await confirmDeleteComment(context, c) || !mounted) return;
    final onCount = widget.onCount;
    final (:error, :gone) = await deleteMyComment(
        ProviderScope.containerOf(context, listen: false), c);
    if (error == null) {
      onCount?.call(-gone);
    } else if (mounted) {
      _say(error, failed: true);
    }
  }

  void _reply(Comment c) {
    setState(() => _replyTo = c);
    final name = c.author?.username;
    if (name != null && !_ctrl.text.startsWith('@$name')) {
      _ctrl.text = '@$name ';
      _ctrl.selection = TextSelection.collapsed(offset: _ctrl.text.length);
    }
    _focus.requestFocus();
  }

  Future<void> _change(Future<String?> change) async {
    final error = await change;
    if (error != null && mounted) _say(error, failed: true);
  }

  @override
  Widget build(BuildContext context) {
    final comments = ref.watch(commentsProvider(widget.postId));
    final rules = ref.watch(commentRulesProvider(widget.postId)).valueOrNull;
    final me = ref.watch(sessionUserIdProvider);
    final mine = ref.watch(currentProfileProvider).valueOrNull;
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final height = MediaQuery.sizeOf(context).height;
    return Padding(
      padding: EdgeInsets.only(bottom: inset),
      child: SizedBox(
        height: (height * .72).clamp(320.0, height),
        // Its own messenger: the answer to a report is a SnackBar, and the
        // page's would be painted under this sheet.
        child: ScaffoldMessenger(
            child: Scaffold(
                backgroundColor: Colors.transparent,
                resizeToAvoidBottomInset: false,
                body: LayoutBuilder(builder: (_, box) => Column(children: [
          Text(tr('Сэтгэгдэл'), style: AppTextStyles.labelLg),
          const SizedBox(height: 8),
          Expanded(
            child: comments.when(
              // What is there stays when only the live channel broke.
              skipError: true,
              loading: () => const SingleChildScrollView(
                  child: CommentsSkeleton()),
              error: (_, __) => Center(
                  child: SingleChildScrollView(child: Column(children: [
                Text(tr('Сэтгэгдэл ачаалж чадсангүй'),
                    style: AppTextStyles.bodySm
                        .copyWith(color: AppColors.textSecondary)),
                TextButton(
                    key: const ValueKey('comment-sheet-retry'),
                    onPressed: () =>
                        ref.invalidate(commentsProvider(widget.postId)),
                    child: Text(tr('Дахин оролдох'))),
              ]))),
              data: (all) {
                final list = orderedComments(
                    all.where((c) => c.moderationStatus != 'rejected').toList(),
                    pinned: rules?.pinned);
                if (list.isEmpty) {
                  return Center(
                    child: SingleChildScrollView(child: Column(children: [
                      Text(tr('Сэтгэгдэл алга байна'), style: AppTextStyles.h3),
                      const SizedBox(height: 6),
                      Text(tr('Эхний сэтгэгдлийг та бичээрэй.'),
                          style: AppTextStyles.bodySm
                              .copyWith(color: AppColors.textSecondary)),
                    ])),
                  );
                }
                return ListView.builder(
                  controller: _scroll,
                  // Reading on: a drag puts the keyboard away.
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: list.length,
                  itemBuilder: (context, i) {
                    final c = list[i];
                    final liked = _likedOverride[c.id] ?? c.isLikedByMe;
                    final likes = c.likesCount +
                        (liked == c.isLikedByMe ? 0 : (liked ? 1 : -1));
                    return _CommentTile(
                      comment: c,
                      isReply: c.parentId != null,
                      isOwn: c.userId == me,
                      canDelete: c.userId == me || widget.myPost,
                      pinned: c.id == rules?.pinned,
                      onPin: !widget.myPost || c.parentId != null
                          ? null
                          : () => _change(pinComment(context, c,
                              pinned: c.id != rules?.pinned)),
                      onEdit: c.userId == me && c.canEdit
                          ? () => _change(editComment(context, c))
                          : null,
                      liked: liked,
                      likes: likes < 0 ? 0 : likes,
                      onPerson: () => _openPerson(c.userId),
                      onLike: () => _toggleLike(c),
                      onLikers: () => _openLikers(c),
                      onReply: () => _reply(c),
                      onReport: () => showReportSheet(context,
                          targetType: 'comment',
                          targetId: c.id,
                          authorId: c.userId,
                          authorName: c.author?.username),
                      onDelete: () => _delete(c),
                    );
                  },
                );
              },
            ),
          ),
          // With large text, over the keyboard of a small phone, a few lines
          // are higher than all that is left. Then this part scrolls.
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: box.maxHeight * .8),
            child: SingleChildScrollView(reverse: true, child: Column(children: [
          if (_replyTo != null)
            Container(
              color: AppColors.bgSurface,
              padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
              child: Row(children: [
                Expanded(
                  child: Text(
                      tr('{0}-д хариулж байна', [UserProfile.labelOf(_replyTo!.author)]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodySm
                          .copyWith(color: AppColors.textSecondary)),
                ),
                IconButton(
                  tooltip: tr('Болих'),
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () => setState(() {
                    _replyTo = null;
                    _ctrl.clear();
                  }),
                ),
              ]),
            ),
          Divider(height: 1, color: AppColors.hairline),
          if (_notice case final notice?)
            Semantics(
              key: const ValueKey('comment-sheet-notice'),
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                    AppSpacing.x4, AppSpacing.x2, AppSpacing.x4, 0),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                          notice.failed
                              ? Icons.error_outline_rounded
                              : Icons.schedule_rounded,
                          size: 16,
                          color: notice.failed
                              ? AppColors.danger
                              : AppColors.textSecondary),
                      const SizedBox(width: AppSpacing.x2),
                      Expanded(
                        child: Text(notice.text,
                            style: AppTextStyles.bodySm.copyWith(
                                color: notice.failed
                                    ? AppColors.danger
                                    : AppColors.textSecondary)),
                      ),
                    ]),
              ),
            ),
          if (rules?.off == true)
            const CommentsClosed()
          else ...[
          TagSuggestions(
              controller: _ctrl,
              maxLength: 500,
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.x3, AppSpacing.x2, AppSpacing.x3, 0)),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x2),
              child: QuickEmoji(controller: _ctrl)),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
              child: Row(children: [
                AppAvatar(
                    imageUrl: mine?.avatarUrl,
                    initial: mine?.initial ?? '?',
                    size: 34),
                const SizedBox(width: AppSpacing.x2),
                Expanded(
                  child: TextField(
                    key: const ValueKey('comment-sheet-input'),
                    controller: _ctrl,
                    focusNode: _focus,
                    minLines: 1,
                    maxLines: 4,
                    maxLength: 500,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(),
                    decoration: InputDecoration(
                      hintText: tr('Сэтгэгдэл бичих…'),
                      hintMaxLines: 1,
                      counterText: '',
                      isDense: true,
                      filled: true,
                      fillColor: AppColors.bgSurface,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(AppRadii.lg),
                          borderSide: BorderSide.none),
                    ),
                  ),
                ),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _ctrl,
                  builder: (_, v, __) => TextButton(
                    key: const ValueKey('comment-sheet-send'),
                    onPressed: v.text.trim().isEmpty || _sending ? null : _send,
                    child: _sending
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(tr('Илгээх')),
                  ),
                ),
              ]),
            ),
          ),
          ],
          ]))),
        ])))),
      ),
    );
  }
}

class _CommentTile extends StatelessWidget {
  final Comment comment;
  final bool isReply, isOwn, canDelete, liked, pinned;
  final int likes;
  final VoidCallback onPerson, onLike, onLikers, onReply, onReport, onDelete;
  final VoidCallback? onPin, onEdit;
  const _CommentTile({
    required this.comment,
    required this.isReply,
    required this.isOwn,
    required this.canDelete,
    required this.liked,
    required this.likes,
    required this.onPerson,
    required this.onLike,
    required this.onLikers,
    required this.onReply,
    required this.onReport,
    required this.onDelete,
    this.pinned = false,
    this.onPin,
    this.onEdit,
  });

  /// The gaps around the word are part of what can be tapped: the word alone
  /// was a 14 px strip.
  Widget _action(String word, VoidCallback onTap) => Semantics(
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
                0, AppSpacing.x1, AppSpacing.x6, AppSpacing.x2),
            child: Text(word,
                style: AppTextStyles.bodyXs.copyWith(
                    color: AppColors.textSecondary,
                    fontWeight: FontWeight.w600)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final a = comment.author;
    final name = UserProfile.labelOf(a);
    void more() => showCommentOptions(
        context,
        commentOptions(
            pinned: pinned,
            onPin: onPin,
            onEdit: onEdit,
            onReport: isOwn ? null : onReport,
            onDelete: canDelete ? onDelete : null));
    return GestureDetector(
      onLongPress: more,
      child: Padding(
      // The bottom 8 is inside the "Хариулах" target below.
      padding: EdgeInsets.fromLTRB(isReply ? 56 : 16, 8, 4, 0),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        GestureDetector(
          excludeFromSemantics: true, // the name beside it is the button
          onTap: onPerson,
          child: AppAvatar(
              imageUrl: a?.avatarUrl,
              initial: name[0].toUpperCase(),
              size: isReply ? 26 : 34),
        ),
        const SizedBox(width: 10),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (pinned) const PinnedCommentLabel(),
            Semantics(
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onPerson,
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: '$name  ',
                        style: AppTextStyles.bodySm
                            .copyWith(fontWeight: FontWeight.w700)),
                    TextSpan(
                        text: comment.when,
                        style: AppTextStyles.bodyXs
                            .copyWith(color: AppColors.textTertiary)),
                  ]),
                ),
              ),
            ),
            const SizedBox(height: 2),
            TaggedText(comment.body, style: AppTextStyles.bodyMd),
            Row(children: [
              _action(tr('Хариулах'), onReply),
              CommentMore(onTap: more),
            ]),
          ]),
        ),
        Semantics(
          button: true,
          label: liked ? tr('Лайкаа болиулах') : tr('Лайк'),
          child: InkWell(
            onTap: onLike,
            onLongPress: onLikers,
            borderRadius: BorderRadius.circular(AppRadii.lg),
            child: SizedBox(
              width: 44,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const SizedBox(height: 6),
                Icon(
                    liked
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    size: 16,
                    color: liked ? AppColors.like : AppColors.textSecondary),
                if (likes > 0)
                  Text('$likes',
                      style: AppTextStyles.bodyXs
                          .copyWith(color: AppColors.textSecondary)),
              ]),
            ),
          ),
        ),
      ]),
    ));
  }
}
