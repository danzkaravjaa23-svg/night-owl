import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/network_video.dart';
import '../../auth/providers/auth_provider.dart';
import '../../../core/services/supabase_service.dart';
import '../../discovery/services/discovery_service.dart';
import '../../dm/services/chat_attachments.dart';
import '../../dm/widgets/chat_attachment_tiles.dart';
import '../../dm/widgets/voice_message.dart';
import '../providers/admin_console_provider.dart';
import '../widgets/admin_widgets.dart';
import '../../../core/l10n/tr.dart';

/// Mounted beneath AdminGate; all pages share guarded pagination and actions.
class AdminRecordsScreen extends ConsumerStatefulWidget {
  final String kind;
  const AdminRecordsScreen({super.key, required this.kind});
  @override
  ConsumerState<AdminRecordsScreen> createState() => _AdminRecordsScreenState();
}

class _AdminRecordsScreenState extends ConsumerState<AdminRecordsScreen> {
  final _search = TextEditingController();
  late final AdminRecordsController _records;
  Timer? _debounce;
  bool _actionOpen = false;
  AdminConsoleAccess get _access => ref.read(adminConsoleAccessProvider)!;
  bool get _content => widget.kind == 'post';
  String get _title => switch (widget.kind) {
        'users' => tr('Хэрэглэгчид'),
        'reports' => tr('Мэдээллүүд'),
        'audit' => tr('Үйлдлийн түүх'),
        _ => tr('Контент'),
      };
  String get _description => switch (widget.kind) {
        'users' =>
          tr('Нэрээр хайж, бүртгэлийн төлөв болон баталгаажуулалтыг удирдаарай.'),
        'reports' =>
          tr('Мэдээлэл бүрийн үндэслэлийг шалгаад, шийдвэрээ шалтгаантай нь бүртгээрэй.'),
        'audit' =>
          tr('Админ үйлдэл, хариуцсан хүн болон шийдвэрийн үндэслэлийн түүх.'),
        _ =>
          tr('Нийтлэл, сэтгэгдлийг хайж шалгана. Устгах үйлдэл бүр аудитын түүхэнд үлдэнэ.'),
      };

  @override
  void initState() {
    super.initState();
    _records = AdminRecordsController(_access, kind: widget.kind)
      ..addListener(_changed);
    unawaited(_records.refresh());
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _records.removeListener(_changed);
    _records.dispose();
    super.dispose();
  }

  Future<void> _refresh() => _records.refresh();
  void _searchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) unawaited(_records.refresh(query: value));
    });
  }

  Future<void> _action(String action, String targetId, String label,
      {String? reportId}) async {
    if (_actionOpen || _records.loading || !_access.session.isCurrent) return;
    final access = _access;
    setState(() => _actionOpen = true);
    final saved = await showAdminAction(context, access,
        action: action,
        targetId: targetId,
        targetLabel: label,
        reportId: reportId);
    if (!mounted || !access.session.isCurrent) return;
    setState(() => _actionOpen = false);
    if (saved) {
      ref.read(postsVersionProvider.notifier).state++;
      ref.read(socialVersionProvider.notifier).state++;
      ref.invalidate(currentProfileProvider);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Үйлдлийг хадгалж, аудитын түүхэнд бүртгэлээ.'))));
      await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) => AdminScaffold(
      title: _title,
      onRefresh: _records.loading || _actionOpen ? null : _refresh,
      child: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
              padding: const EdgeInsets.all(20),
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                // The header already shows _title (DS-06: no second copy).
                AdminIntro(subtitle: _description),
                if (widget.kind == 'users' || _content) ...[
                  TextField(
                      controller: _search,
                      onChanged: _searchChanged,
                      maxLength: 100,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (value) {
                        _debounce?.cancel();
                        _records.refresh(query: value);
                      },
                      decoration: InputDecoration(
                          counterText: '',
                          prefixIcon: const Icon(AppIcons.search),
                          hintText: widget.kind == 'users'
                              ? tr('Нэр эсвэл @username')
                              : tr('Контентоос хайх'),
                          labelText: tr('Хайх'))),
                  const SizedBox(height: 18),
                ],
                if (widget.kind == 'reports') ...[
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final filter in [
                      ('pending', tr('Хүлээгдэж буй')),
                      ('resolved', tr('Шийдвэрлэсэн')),
                      ('reviewed', tr('Үндэслэлгүй'))
                    ])
                      ChoiceChip(
                          label: Text(filter.$2),
                          selected: _records.status == filter.$1,
                          onSelected: _actionOpen
                              ? null
                              : (_) => _records.refresh(filter: filter.$1))
                  ]),
                  const SizedBox(height: 18),
                ],
                if (_content) ...[
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final filter in [
                      ('post', tr('Нийтлэл')),
                      ('comment', tr('Сэтгэгдэл'))
                    ])
                      ChoiceChip(
                          label: Text(filter.$2),
                          selected: _records.kind == filter.$1,
                          onSelected: _actionOpen
                              ? null
                              : (_) => _records.refresh(contentKind: filter.$1))
                  ]),
                  const SizedBox(height: 18),
                ],
                if (_records.error != null)
                  AdminMessage(
                      icon: Icons.cloud_off_rounded,
                      title: tr('Уншиж чадсангүй'),
                      message: _records.error!.message,
                      onRetry: _records.loading
                          ? null
                          : _records.items.isEmpty
                              ? _refresh
                              : _records.loadMore),
                if (_records.loading && _records.items.isEmpty)
                  const AdminLoading(),
                if (!_records.loading &&
                    _records.error == null &&
                    _records.items.isEmpty)
                  AdminMessage(
                      icon: widget.kind == 'reports'
                          ? Icons.task_alt
                          : Icons.search_off,
                      title: widget.kind == 'reports'
                          ? tr('Энэ төлөвт мэдээлэл алга')
                          : tr('Илэрц олдсонгүй'),
                      message: widget.kind == 'reports'
                          ? tr('Өөр төлөв сонгох эсвэл дараа дахин шалгаарай.')
                          : widget.kind == 'audit'
                              ? tr('Админ үйлдлүүд энд бүртгэгдэнэ.')
                              : tr('Хайлтаа өөрчилж дахин оролдоорой.')),
                for (final row in _records.items)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: AdminCard(
                          key: ValueKey('admin-${_records.kind}-${row['id']}'),
                          child: switch (widget.kind) {
                            'users' => _user(row),
                            'reports' => _report(row),
                            'audit' => _audit(row),
                            _ => _post(row),
                          })),
                if (_records.items.isNotEmpty && _records.hasMore) ...[
                  const SizedBox(height: 6),
                  OutlinedButton.icon(
                      onPressed: _records.loading ? null : _records.loadMore,
                      icon: const Icon(Icons.expand_more),
                      label: Text(
                          _records.loading ? tr('Уншиж байна…') : tr('Цааш үзэх'))),
                ],
                const SizedBox(height: 24),
              ])));

  Widget _user(Map<String, dynamic> row) {
    final id = adminText(row, 'id');
    final username = adminText(row, 'username', tr('хэрэглэгч'))
        .replaceFirst(RegExp(r'^@+'), '');
    final name = adminText(row, 'full_name', '@$username');
    final admin = row['is_admin'] == true;
    final banned = row['is_banned'] == true;
    final verified = row['is_verified'] == true;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        AppAvatar(
            imageUrl: row['avatar_url'] as String?,
            size: 44,
            initial: name.characters.first),
        const SizedBox(width: 12),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, style: AppTextStyles.h3),
          const SizedBox(height: 4),
          Text('@$username', style: AppTextStyles.bodySm)
        ])),
        _menu([
          if (!admin) banned ? 'unban_user' : 'ban_user',
          verified ? 'unverify_user' : 'verify_user'
        ], (action) => _action(action, id, '@$username')),
      ]),
      const SizedBox(height: 14),
      Wrap(spacing: 7, runSpacing: 7, children: [
        if (admin) AdminTag(tr('Админ')),
        if (banned) AdminTag(tr('Хориглосон'), warning: true),
        if (verified) AdminTag(tr('Баталгаажсан')),
        if (!admin && !banned && !verified) AdminTag(tr('Идэвхтэй')),
      ]),
      const SizedBox(height: 12),
      Text(tr('Бүртгүүлсэн: {0}', [adminDate(row['created_at'])]),
          style: AppTextStyles.bodySm),
      const SizedBox(height: 6),
      TextButton.icon(
          onPressed: () => context.push('/creator/$id'),
          icon: const Icon(AppIcons.profile, size: 18),
          label: Text(tr('Профайл үзэх'))),
    ]);
  }

  Widget _report(Map<String, dynamic> row) {
    final id = adminText(row, 'id');
    final type = adminText(row, 'target_type');
    final target = adminText(row, 'target_id');
    final author = adminText(row, 'target_author_id');
    final pending = row['status'] == 'pending';
    // A reported chat photo, video, voice message or file lives in the private
    // chat bucket; a moderator may read it once it is reported.
    final chatMedia = adminText(row, 'target_chat_media');
    final sent = chatMediaKind(chatMedia);
    final excerpt = adminText(row, 'target_excerpt');
    final tile = BoxDecoration(
        color: AppColors.bgSurface, borderRadius: AppRadii.lgR);
    final media = adminText(row, 'target_media_url').isNotEmpty
        ? adminText(row, 'target_media_url')
        : chatMedia.isEmpty
            ? ''
            : SupabaseService.client.storage
                .from('chat')
                .getPublicUrl(chatMedia);
    final reason = adminReportReason(row['reason']) ??
        adminText(row, 'reason', tr('Мэдээлэл'));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Text(reason, style: AppTextStyles.h3)),
        _menu(
            pending
                ? [
                    'resolve_report',
                    'dismiss_report',
                    if ((type == 'post' || type == 'comment') &&
                        target.isNotEmpty)
                      'delete_$type',
                    if (author.isNotEmpty || type == 'user') 'ban_user'
                  ]
                : ['reopen_report'], (action) {
          if (action == 'ban_user') {
            _action(action, author.isNotEmpty ? author : target,
                tr('Мэдээлэгдсэн хэрэглэгч'),
                reportId: id);
          } else if (action.startsWith('delete_')) {
            _action(action, target,
                adminText(row, 'target_excerpt', tr('Мэдээлэгдсэн контент')),
                reportId: id);
          } else {
            _action(action, id, reason);
          }
        }),
      ]),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 8, children: [
        AdminTag(switch (type) {
          'post' => tr('Нийтлэл##Post'),
          'comment' => tr('Сэтгэгдэл##Comment'),
          'story' => 'Story',
          'message' => tr('Сонгосон мессеж'),
          'group_message' => tr('Сонгосон групп мессеж'),
          'event' => tr('Эвент'),
          'review' => tr('Газрын үнэлгээ'),
          'note' => tr('Тэмдэглэл'),
          'collection' => tr('Цуглуулга'),
          'venue' => tr('Газар'),
          _ => tr('Хэрэглэгч')
        }),
        AdminTag(
            pending
                ? tr('Хүлээгдэж буй')
                : row['status'] == 'resolved'
                    ? tr('Шийдвэрлэсэн')
                    : tr('Үндэслэлгүй'),
            warning: pending),
      ]),
      const SizedBox(height: 14),
      Text(
          adminText(row, 'target_excerpt',
              tr('Контентын текст байхгүй эсвэл устсан байна.')),
          style: AppTextStyles.bodyMd.copyWith(height: 1.5)),
      if (media.isNotEmpty) ...[
        const SizedBox(height: 12),
        if (isVideoUrl(media))
          NetworkVideo(
              url: media, height: 240, autoplay: false, showControls: true)
        else if (sent == ChatMediaKind.voice)
          VoiceMessageTile(
              url: media,
              length: voiceLengthIn(excerpt),
              isMe: false,
              decoration: tile)
        else if (sent == ChatMediaKind.file)
          FileMessageTile(
              url: media,
              name: fileNameIn(excerpt, chatMedia),
              isMe: false,
              decoration: tile,
              maxWidth: double.infinity)
        else
          AuthorizedImage(
              imageUrl: media,
              width: double.infinity,
              height: 220,
              fit: BoxFit.contain),
      ],
      if (adminText(row, 'details').isNotEmpty) ...[
        const SizedBox(height: 12),
        Text(tr('Тайлбар##Details'), style: AppTextStyles.labelMd),
        const SizedBox(height: 5),
        Text(adminText(row, 'details'),
            style: AppTextStyles.bodyMd.copyWith(height: 1.5))
      ],
      const SizedBox(height: 14),
      Text(tr('Мэдээлсэн: @{0}', [adminText(row, 'reporter_username', tr('хэрэглэгч'))]),
          style: AppTextStyles.bodySm),
      const SizedBox(height: 4),
      Text(adminDate(row['created_at']), style: AppTextStyles.bodySm),
      if (type == 'post' && target.isNotEmpty)
        TextButton.icon(
            onPressed: () => context.push('/post/$target'),
            icon: const Icon(Icons.open_in_new, size: 18),
            label: Text(tr('Нийтлэл үзэх'))),
    ]);
  }

  Widget _post(Map<String, dynamic> row) {
    final body = adminText(row, 'body');
    final media = adminText(row, 'media_url');
    final kind = _records.kind;
    final id = adminText(row, 'id');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
            child: Text('@${adminText(row, 'username', tr('хэрэглэгч'))}',
                style: AppTextStyles.h3)),
        _menu(
            ['delete_$kind'],
            (action) =>
                _action(action, id, body.isEmpty ? tr('Сонгосон контент') : body)),
      ]),
      Text(adminDate(row['created_at']), style: AppTextStyles.bodySm),
      const SizedBox(height: 14),
      if (body.isNotEmpty)
        Text(body, style: AppTextStyles.bodyMd.copyWith(height: 1.5)),
      if (media.isNotEmpty &&
          !RegExp(r'\.(mp4|mov|webm)(\?|$)', caseSensitive: false)
              .hasMatch(media)) ...[
        const SizedBox(height: 14),
        ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.md),
            child: AuthorizedImage(
                imageUrl: media,
                width: double.infinity,
                height: 200,
                fit: BoxFit.cover,
                errorWidget: (_, __, ___) => Padding(
                    padding: const EdgeInsets.all(20),
                    child:
                        Text(tr('Медиа нээж чадсангүй. Нийтлэлээс шалгана уу.'))))),
      ],
      if (kind == 'post')
        TextButton.icon(
            onPressed: () => context.push('/post/$id'),
            icon: const Icon(Icons.open_in_new, size: 18),
            label: Text(tr('Нийтлэл үзэх'))),
    ]);
  }

  Widget _audit(Map<String, dynamic> row) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.fact_check_outlined, color: AppColors.silver, size: 24),
        const SizedBox(height: 12),
        Text(adminActionLabel(adminText(row, 'action')),
            style: AppTextStyles.h3),
        const SizedBox(height: 8),
        Text(
            '@${adminText(row, 'actor_username', tr('админ'))} · ${adminDate(row['created_at'])}',
            style: AppTextStyles.bodySm),
        const SizedBox(height: 14),
        Text(adminText(row, 'reason', tr('Шалтгаан бүртгэгдээгүй')),
            style: AppTextStyles.bodyMd.copyWith(height: 1.5)),
        const SizedBox(height: 14),
        Text(tr('Холбогдох бүртгэл'), style: AppTextStyles.labelMd),
        const SizedBox(height: 5),
        SelectableText(
            '${adminText(row, 'target_type')} · ${adminText(row, 'target_id')}',
            style: AppTextStyles.bodySm),
      ]);

  Widget _menu(List<String> actions, ValueChanged<String> onSelected) =>
      PopupMenuButton<String>(
          tooltip: tr('Удирдах үйлдлүүд'),
          enabled: !_actionOpen && !_records.loading,
          onSelected: onSelected,
          icon: Icon(AppIcons.more, color: AppColors.textSecondary),
          itemBuilder: (_) => [
                for (final action in actions)
                  PopupMenuItem(
                      value: action,
                      child: Text(adminActionLabel(action),
                          style: AppTextStyles.bodyMd.copyWith(
                              color: adminActionDestructive(action)
                                  ? AppColors.danger
                                  : AppColors.textPrimary)))
              ]);
}

/// Moderator labels for report reasons (old and Instagram-style ones).
String? adminReportReason(Object? code) => switch (code) {
      'spam' => tr('Залилан, луйвар эсвэл спам'),
      'harassment' => tr('Дээрэлхэх, хүсээгүй харилцаа'),
      'nudity' => tr('Нүцгэн байдал, бэлгийн агуулга'),
      'violence' => tr('Хүчирхийлэл, аюултай бүлэглэл'),
      'hate' => tr('Үзэн ядалт, ялгаварлал'),
      'self_harm' => tr('Амиа хорлох, өөрийгөө гэмтээх'),
      'exploitation' => tr('Мөлжлөг, хүн худалдаалах'),
      'restricted_goods' => tr('Хориотой бараа'),
      'child_safety' => tr('Хүүхдийн аюулгүй байдал'),
      'false_info' => tr('Худал мэдээлэл'),
      'ip' => tr('Оюуны өмч'),
      'impersonation' => tr('Өөр хүний дүр эсгэх'),
      'underage' => tr('Насанд хүрээгүй'),
      'other' => tr('Бусад##Other'),
      _ => null,
    };
