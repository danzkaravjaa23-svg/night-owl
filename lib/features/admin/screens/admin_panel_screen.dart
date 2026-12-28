import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/router/app_router.dart' show AppRoutes;
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/settings_rows.dart';
import '../../auth/services/second_step.dart';
import '../providers/admin_console_provider.dart';
import '../services/admin_console_service.dart';
import '../widgets/admin_gate.dart';
import '../widgets/admin_widgets.dart';
import '../../../core/l10n/tr.dart';

class AdminPanelScreen extends StatelessWidget {
  const AdminPanelScreen({super.key});
  @override
  Widget build(BuildContext context) => const AdminGate(child: _Dashboard());
}

class _Dashboard extends ConsumerStatefulWidget {
  const _Dashboard();
  @override
  ConsumerState<_Dashboard> createState() => _DashboardState();
}

class _DashboardState extends ConsumerState<_Dashboard> {
  late AdminConsoleSummary _summary;
  bool _loading = false;
  AdminConsoleFailure? _error;
  @override
  void initState() {
    super.initState();
    _summary = ref.read(adminConsoleAccessProvider)!.summary;
  }

  Future<void> _refresh() async {
    if (_loading) return;
    final access = ref.read(adminConsoleAccessProvider)!;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final summary = await access.service.summary(access.session);
      if (mounted && access.session.isCurrent) {
        setState(() => _summary = summary);
      }
    } catch (error) {
      if (mounted && access.session.isCurrent) {
        setState(() => _error = error is AdminConsoleFailure
            ? error
            : const AdminConsoleFailure('network'));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => AdminScaffold(
      title: tr('Админ панел'),
      onRefresh: _loading ? null : _refresh,
      child: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
              padding: const EdgeInsets.all(AppSpacing.page),
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                AdminIntro(
                    title: tr('Хамт олноо хамгаалъя'),
                    subtitle:
                        tr('Мэдээллийг шалгаж, хэрэглэгчид болон контентыг нэг дор удирдаарай.')),
                if (_loading) const LinearProgressIndicator(),
                if (_error != null)
                  AdminMessage(
                      icon: Icons.cloud_off,
                      title: tr('Шинэчилж чадсангүй'),
                      message: _error!.message,
                      onRetry: _refresh),
                if (!_twoStep) ...[
                  _tinted(SettingsRow(
                      key: const ValueKey('admin-two-step-off'),
                      icon: Icons.gpp_maybe_outlined,
                      title: tr('Админ эрхээ хамгаалаарай'),
                      subtitle: tr(
                          '2 шатлалт нэвтрэлт унтраалттай. Асаахад 1 минут.'),
                      onTap: () => context.push(AppRoutes.twoStep))),
                  const SizedBox(height: AppSpacing.x3),
                ],
                _pendingReports(),
                // Settings rhythm (settings_rows kit): 28 between sections,
                // 12 from a label to its card.
                const SizedBox(height: 28),
                SettingsSectionLabel(tr('Удирдлага')),
                const SizedBox(height: AppSpacing.x3),
                SettingsCard(children: [
                  _navigation(Icons.people_outline, tr('Хэрэглэгчид'),
                      tr('Хайх, баталгаажуулах, хориг удирдах'), '/admin/users'),
                  const SettingsDivider(),
                  _navigation(
                      Icons.article_outlined,
                      tr('Контент'),
                      tr('Нийтлэхийн өмнөх шалгалт, зөвшөөрөх эсвэл татгалзах'),
                      '/admin/content'),
                  const SettingsDivider(),
                  _navigation(
                      Icons.history_rounded,
                      tr('Үйлдлийн түүх'),
                      tr('Хэн, хэзээ, ямар үндэслэлээр өөрчилснийг харах'),
                      '/admin/audit'),
                  if (_twoStep) ...[
                    const SettingsDivider(),
                    _navigation(
                        Icons.verified_user_outlined,
                        tr('2 шатлалт нэвтрэлт'),
                        tr('Асаалттай. Нөөц төхөөрөмж нэмэх'),
                        AppRoutes.twoStep),
                  ],
                ]),
                const SizedBox(height: 28),
                SettingsSectionLabel(tr('Аппын тойм')),
                const SizedBox(height: AppSpacing.x3),
                LayoutBuilder(builder: (context, constraints) {
                  final columns = constraints.maxWidth > 650
                      ? 3
                      : MediaQuery.textScalerOf(context).scale(14) > 20
                          ? 1
                          : 2;
                  final width =
                      (constraints.maxWidth - (columns - 1) * 12) / columns;
                  return Wrap(spacing: 12, runSpacing: 12, children: [
                    for (final item in [
                      ('users', tr('Хэрэглэгч##Users'), Icons.people_outline),
                      ('posts', tr('Нийтлэл'), Icons.grid_view_rounded),
                      ('comments', tr('Сэтгэгдэл'), AppIcons.comment),
                      ('venues', tr('Газар##Places'), AppIcons.venue),
                      ('events', tr('Эвент##Events'), Icons.event_outlined),
                      ('banned_users', tr('Хориглосон'), Icons.block_rounded),
                    ])
                      SizedBox(
                          width: width,
                          child: AdminCard(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Icon(item.$3,
                                    size: 22, color: AppColors.silver),
                                const SizedBox(height: 14),
                                Text('${_summary.counts[item.$1]}',
                                    style: AppTextStyles.h1),
                                const SizedBox(height: AppSpacing.x1),
                                Text(item.$2, style: AppTextStyles.bodyMd)
                              ])))
                  ]);
                }),
                const SizedBox(height: 28),
                SettingsSectionLabel(tr('Хөтөлбөрүүд')),
                const SizedBox(height: AppSpacing.x3),
                SettingsCard(children: [
                  _navigation(Icons.auto_awesome_outlined, tr('Онцгой эвентүүд'),
                      tr('Онцлох эвентүүдийг сонгох'), '/admin/featured-events'),
                  const SettingsDivider(),
                  _navigation(
                      Icons.local_fire_department_outlined,
                      tr('Онцлох газрууд'),
                      tr('Газар нэмэх, онцлохыг сонгох'),
                      '/admin/featured-venues'),
                  const SettingsDivider(),
                  _navigation(
                      Icons.redeem_outlined,
                      tr('Өд'),
                      tr('Түнш газар, ажилтан, тараасан өд'),
                      AppRoutes.adminFeathers),
                  const SettingsDivider(),
                  _navigation(Icons.insights_outlined, tr('Эхний туршилт'),
                      tr('Creator, газар, контент ба үр дүн'), '/admin/pilot'),
                ]),
                const SizedBox(height: AppSpacing.x4),
              ])));

  Widget _navigation(
          IconData icon, String title, String subtitle, String route) =>
      SettingsRow(
          icon: icon,
          title: title,
          subtitle: subtitle,
          onTap: () => context.push(route));

  /// Reports waiting for a decision: a tinted card above the grouped rows.
  /// It holds one kit row behind the same 6 px inset as [SettingsCard], so
  /// its icon tile, text and chevron line up with the rows below at every
  /// width (the tile hides with theirs on narrow screens with large text).
  Widget _pendingReports() => _tinted(SettingsRow(
      icon: Icons.flag_outlined,
      title: tr('Шалгах мэдээлэл'),
      subtitle: tr('{0} мэдээлэл шийдвэр хүлээж байна',
          [_summary.counts['pending_reports']]),
      onTap: () => context.push('/admin/reports')));

  Widget _tinted(Widget row) => Material(
      color: AppColors.silver.withValues(alpha: .1),
      borderRadius: AppRadii.lgR,
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: const EdgeInsets.all(6), child: row));

  /// The page is built anew after another one closed (AdminGate).
  late final _twoStep = ref.read(secondStepProvider).on;
}
