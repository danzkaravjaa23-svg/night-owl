import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/theme/theme_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/utils/auth_return.dart';
import '../../../core/utils/phone_app.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/feather_icon.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/settings_rows.dart';
import '../../auth/providers/auth_provider.dart';
import '../../../models/user_profile.dart';
import '../../../core/providers/user_settings_provider.dart';
import '../../../core/widgets/policy_links.dart';
import '../../../core/widgets/update_notice.dart' show installedBuildProvider;
import '../../auth/services/account_metadata_service.dart';
import '../../../core/services/push_service.dart';
import '../../notifications/notice_kinds_sheet.dart';
import '../../notifications/push_nudge.dart';
import '../../../core/l10n/language_provider.dart';
import '../../shell/app_tour.dart' show tourProvider;
import '../../../core/l10n/tr.dart';

/// The commit of an Android test build (tools/deployment/build_android.ps1).
const _buildLabel = String.fromEnvironment('BUILD_LABEL');

class SettingsScreen extends ConsumerStatefulWidget {
  final AccountMetadataService? metadataService;
  const SettingsScreen({super.key, this.metadataService});
  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen>
    with WidgetsBindingObserver {
  /// iOS notification permission ('authorized' | 'denied' | 'notDetermined');
  /// re-read on resume because it can change in iOS Settings.
  String? _pushStatus;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshPushStatus();
  }

  @override
  void dispose() {
    _testPushTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshPushStatus();
  }

  Future<void> _refreshPushStatus() async {
    final push = ref.read(pushChannelProvider);
    if (!push.supported) return;
    final status = await push.status();
    if (mounted && status != _pushStatus) setState(() => _pushStatus = status);
  }

  void _toast(String msg) => ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));

  bool _savingConsent = false;
  bool _signingOut = false;

  Future<void> _setAnalyticsConsent(bool value) async {
    if (_savingConsent) return;
    final owner = ref.read(sessionUserIdProvider);
    if (owner == null) return;
    setState(() => _savingConsent = true);
    try {
      final applied = await (widget.metadataService ?? AccountMetadataService())
          .update({'discovery_analytics_consent': value}, ownerId: owner);
      if (!mounted || owner != ref.read(sessionUserIdProvider)) return;
      if (!applied) _toast(tr('Хаяг өөрчлөгдсөн байна. Дахин нэвтэрч оролдоорой.'));
    } catch (_) {
      if (mounted && owner == ref.read(sessionUserIdProvider)) {
        _toast(tr('Зөвшөөрлийг хадгалж чадсангүй. Дахин оролдоорой.'));
      }
    } finally {
      if (mounted) setState(() => _savingConsent = false);
    }
  }

  Future<void> _signOut() async {
    if (_signingOut) return;
    setState(() => _signingOut = true);
    AuthReturn.leaving = true;
    try {
      // Stop this phone receiving the account's pushes before the session ends.
      await unregisterPushDevice();
      await Supabase.instance.client.auth.signOut();
      if (mounted) context.go(AppRoutes.authLanding);
    } catch (_) {
      if (!mounted) return;
      // Without a network only the message to the server is missing: this
      // phone is signed out already.
      if (Supabase.instance.client.auth.currentUser == null) {
        context.go(AppRoutes.authLanding);
      } else {
        _toast(tr('Гарч чадсангүй. Холболтоо шалгаад дахин оролдоорой.'));
      }
    } finally {
      AuthReturn.leaving = false;
      if (mounted) setState(() => _signingOut = false);
    }
  }

  /// Профайл засах — тусгай editProfile route (/auth/setup биш: router
  /// бүртгэл дууссан хэрэглэгчийг feed руу буцаадаг). Буцаж ирэхэд шинэчилнэ.
  Future<void> _openEditProfile() async {
    await context.push(AppRoutes.editProfile);
    if (mounted) ref.invalidate(currentProfileProvider);
  }

  // Switch-үүдийг мөр дарахад ч, switch дарахад ч ижил замаар солино
  Future<void> _setNotifLikes(bool v) async {
    try {
      await ref.read(userSettingsProvider.notifier).setNotifications(v);
    } catch (_) {
      if (mounted) _toast(tr('Тохиргоо хадгалж чадсангүй'));
    }
  }

  Future<void> _setSound(bool value) async {
    try {
      await ref.read(userSettingsProvider.notifier).setSound(value);
    } catch (_) {
      if (mounted) _toast(tr('Тохиргоо хадгалж чадсангүй'));
    }
  }

  /// The switch shows ON only when the preference is on AND iOS allows
  /// notifications; turning it on asks iOS (or opens iOS Settings) instead
  /// of silently saving a preference that cannot deliver anything.
  Future<void> _setPush(bool value) async {
    final pushOn = ref.read(userSettingsProvider).push;
    if (value != pushOn) {
      try {
        await ref.read(userSettingsProvider.notifier).setPush(value);
      } catch (_) {
        if (mounted) _toast(tr('Тохиргоо хадгалж чадсангүй'));
        return;
      }
    }
    if (!value || !mounted) return;
    final status = await turnPushOn(ref, toast: (message) {
      if (mounted) _toast(message);
    });
    if (mounted && status != _pushStatus) setState(() => _pushStatus = status);
  }

  bool _testingPush = false;
  Timer? _testPushTimer;

  /// Sends a real push to this account's devices and says what Apple answered.
  Future<void> _sendTestPush() async {
    if (_testingPush) return;
    final registration = ref.read(pushRegistrationProvider);
    setState(() => _testingPush = true);
    String message;
    try {
      message = await _runPushTest(registration);
    } catch (_) {
      message = tr('Одоогоор шалгах боломжгүй байна.');
    }
    if (!mounted) return;
    setState(() => _testingPush = false);
    _toast(message);
  }

  Future<String> _runPushTest(PushRegistration registration) async {
    final request = await registration.requestTest();
    if (request['ok'] != true) {
      return switch (request['reason']) {
        'no_device' => tr('Энэ утас бүртгэгдээгүй байна. '
            'Push мэдэгдлийг унтраагаад дахин асаана уу.'),
        'rate_limited' => tr('Түр хүлээгээд дахин оролдоно уу.'),
        'disabled' => tr('Push одоогоор идэвхгүй байна.'),
        _ => tr('Одоогоор шалгах боломжгүй байна.'),
      };
    }
    final id = request['id'];
    if (id is! String) throw const FormatException('Test push has no id');
    for (var poll = 0; poll < 12 && mounted; poll++) {
      // Cancelled with the screen: the wait then never ends, nor the polling.
      final gap = Completer<void>();
      _testPushTimer = Timer(const Duration(seconds: 1), gap.complete);
      await gap.future;
      final result = await registration.testResult(id);
      switch (result['state']) {
        case 'accepted':
          return tr('Apple хүлээн авлаа. Мэдэгдэл хэдхэн секундэд ирнэ.');
        case 'failed':
          final detail = _pushTestFailure(result['results']);
          return detail == null
              ? tr('Илгээж чадсангүй.')
              : tr('Илгээж чадсангүй ({0}).', [detail]);
      }
    }
    return tr('Хариу хүлээгдэж байна. Мэдэгдэл ирэх эсэхийг харна уу.');
  }

  /// Apple's first stated reason, else the first HTTP status.
  static Object? _pushTestFailure(Object? results) {
    final rows = results is List ? results.whereType<Map>() : const <Map>[];
    for (final key in ['reason', 'status']) {
      for (final row in rows) {
        final value = row[key];
        if (value is num || (value is String && value.isNotEmpty)) return value;
      }
    }
    return null;
  }

  Future<void> _setActivityStatus(bool value) async {
    try {
      await ref.read(userSettingsProvider.notifier).setActivity(value);
    } catch (_) {
      if (mounted) _toast(tr('Тохиргоо хадгалж чадсангүй'));
    }
  }

  Future<void> _setThemeMode(ThemeMode mode) async {
    try {
      await ref.read(themeModeProvider.notifier).setMode(mode);
    } catch (_) {
      if (mounted) {
        _toast(tr('Өнгөний горим хадгалж чадсангүй. Дахин оролдоно уу.'));
      }
    }
  }

  Future<void> _setLanguage(String language) async {
    try {
      await ref.read(languageProvider.notifier).choose(language);
    } catch (_) {
      if (mounted) _toast(tr('Тохиргоо хадгалж чадсангүй'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final profileAsync = ref.watch(currentProfileProvider);
    final owner = ref.watch(sessionUserIdProvider);
    final authUser =
        owner == null ? null : ref.watch(authUserProvider).valueOrNull;
    final analytics =
        authUser?.userMetadata?['discovery_analytics_consent'] == true;
    final preferences = ref.watch(userSettingsProvider);
    final notifLikes = preferences.notifications;
    final notifSound = preferences.sound;
    final pushOn = preferences.push && _pushStatus == 'authorized';
    final pushSupported = ref.read(pushChannelProvider).supported;
    final pushRegistration = ref.watch(pushRegistrationStateProvider);
    final activityStatus = preferences.activity;
    final themeMode = ref.watch(themeModeProvider);
    final build = ref.watch(installedBuildProvider).valueOrNull;

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(children: [
              AppHeader.title(
                  title: tr('Тохиргоо'), fallbackLocation: AppRoutes.profile),
              Expanded(
                child: ListView(
                  padding: EdgeInsets.fromLTRB(20, 12, 20,
                      32 + MediaQuery.paddingOf(context).bottom),
                  children: [
                    profileAsync.when(
                      data: (p) =>
                          _ProfileCard(profile: p, onTap: _openEditProfile),
                      loading: () => const _ProfileCardSkeleton(),
                      error: (_, __) =>
                          _ProfileCard(profile: null, onTap: _openEditProfile),
                    ),
                    const SizedBox(height: 24),
                    SettingsCard(children: [
                      _AppearanceChooser(
                          selected: themeMode, onChanged: _setThemeMode),
                    ]),
                    const SizedBox(height: 12),
                    SettingsCard(children: [
                      _LanguageChooser(
                          selected: ref.watch(languageProvider),
                          onChanged: _setLanguage),
                    ]),
                    const SizedBox(height: 28),
                    SettingsSectionLabel(tr('Таны бүртгэл')),
                    const SizedBox(height: 12),
                    SettingsCard(children: [
                      SettingsRow(
                          icon: AppIcons.profile,
                          title: tr('Профайл засах'),
                          subtitle: tr('Нэр, зураг, танилцуулга'),
                          onTap: _openEditProfile),
                      const SettingsDivider(),
                      SettingsRow(
                          icon: Icons.lock_outline,
                          title: tr('Нууц үг солих'),
                          onTap: () => context.push(AppRoutes.changePassword)),
                    ]),
                    const SizedBox(height: 28),
                    SettingsSectionLabel(tr('Нууцлал ба мэдэгдэл')),
                    const SizedBox(height: 12),
                    SettingsCard(children: [
                      SettingsRow(
                          icon: Icons.lock_person_outlined,
                          title: tr('Нууцлал, хүсэлтүүд'),
                          subtitle: tr('Хэн холбогдох, дуугүй болгосон, блоклосон'),
                          onTap: () => context.push('/privacy'),
                          enabled: !profileAsync.isLoading),
                      const SettingsDivider(),
                      SettingsRow(
                          icon: AppIcons.notifications,
                          title: tr('Апп доторх мэдэгдэл'),
                          subtitle: tr('Энэ төхөөрөмж дээр'),
                          onTap: () => _setNotifLikes(!notifLikes),
                          trailing: SettingsSwitch(
                              value: notifLikes, onChanged: _setNotifLikes)),
                      const SettingsDivider(),
                      SettingsRow(
                          icon: Icons.music_note_outlined,
                          title: tr('Мэдэгдлийн дуу'),
                          subtitle: notifLikes
                              ? tr('Шинэ мессеж, мэдэгдэлд зөөлөн дуу. '
                                  'Утасны чимээгүй горимыг дагана.')
                              : tr('Апп доторх мэдэгдэл асаалттай үед ажиллана'),
                          enabled: notifLikes,
                          onTap: () => _setSound(!notifSound),
                          trailing: SettingsSwitch(
                              value: notifLikes && notifSound,
                              onChanged: notifLikes ? _setSound : null)),
                      const SettingsDivider(),
                      if (pushSupported) ...[
                        SettingsRow(
                            icon: Icons.notifications_active_outlined,
                            title: tr('Push мэдэгдэл'),
                            subtitle: _pushStatus == 'denied'
                                ? tr('iPhone-ий Тохиргоо → Мэдэгдэл хэсгээс зөвшөөрнө үү')
                                : tr('Апп хаалттай үед ч мессеж, мэдэгдэл ирнэ'),
                            onTap: () => _setPush(!pushOn),
                            trailing: SettingsSwitch(
                                value: pushOn, onChanged: _setPush)),
                        if (pushOn) ...[
                          if (pushRegistration != PushRegistrationState.unknown)
                            _PushStatusLine(
                                failed: pushRegistration ==
                                    PushRegistrationState.failed,
                                onRetry: () => ref
                                    .read(pushSyncRequestProvider.notifier)
                                    .state++),
                          const SettingsDivider(),
                          SettingsRow(
                              key: const ValueKey('notice-kinds'),
                              icon: Icons.tune_rounded,
                              title: tr('Ямар мэдэгдэл авах'),
                              subtitle: tr('Мессеж, лайк, сэтгэгдэл, дагагч…'),
                              onTap: () => showNoticeKindsSheet(context)),
                          const SettingsDivider(),
                          SettingsRow(
                              icon: Icons.send_outlined,
                              title: tr('Туршилтын мэдэгдэл илгээх'),
                              subtitle: tr('Энэ утсанд push ирж байгааг шалгана'),
                              enabled: !_testingPush,
                              onTap: _sendTestPush,
                              trailing: _testingPush
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2))
                                  : null),
                        ],
                        const SettingsDivider(),
                      ] else if (isPhoneApp) ...[
                        SettingsRow(
                            icon: Icons.notifications_off_outlined,
                            title: tr('Push мэдэгдэл'),
                            subtitle: pushMissingHint),
                        const SettingsDivider(),
                      ],
                      SettingsRow(
                          icon: Icons.radar_outlined,
                          title: tr('Идэвхтэй төлөв'),
                          subtitle: tr('Энэ төхөөрөмжөөс идэвхтэй төлөв харуулах'),
                          onTap: () => _setActivityStatus(!activityStatus),
                          trailing: SettingsSwitch(
                              value: activityStatus,
                              onChanged: _setActivityStatus)),
                      const SettingsDivider(),
                      SettingsRow(
                          icon: Icons.insights_outlined,
                          title: tr('Хэрэглээний статистик'),
                          subtitle:
                              tr('Сайжруулахад туслах зорилгоор нээсэн хуудас, '
                              'хадгалалт зэрэг үйлдлийг бүртгэхийг зөвшөөрнө. '
                              'Сонголттой, хүссэн үедээ унтрааж болно.'),
                          enabled: owner != null && !_savingConsent,
                          onTap: () => _setAnalyticsConsent(!analytics),
                          trailing: SettingsSwitch(
                              value: analytics,
                              onChanged: owner == null || _savingConsent
                                  ? null
                                  : _setAnalyticsConsent)),
                    ]),
                    const SizedBox(height: 28),
                    const SettingsSectionLabel('Night Owl'),
                    const SizedBox(height: 12),
                    SettingsCard(children: [
                      if (profileAsync.asData?.value?.canModerate(owner) ==
                          true) ...[
                        SettingsRow(
                            icon: Icons.admin_panel_settings_outlined,
                            title: tr('Админ панел'),
                            subtitle:
                                tr('Гомдол, хэрэглэгч, контент ба үйлдлийн түүх'),
                            onTap: () => context.push(AppRoutes.adminPanel)),
                        const SettingsDivider(),
                      ],
                      SettingsRow(
                          icon: Icons.business_center_outlined,
                          title: tr('Бизнес самбар'),
                          subtitle: tr('Газрынхаа мэдээллийг удирдах'),
                          onTap: () => context.push(AppRoutes.business)),
                      const SettingsDivider(),
                      SettingsRow(
                          icon: Icons.redeem_outlined,
                          glyph: const FeatherIcon(),
                          title: tr('Өд'),
                          subtitle: tr('Найзаа урьж, газар очиж цуглуулах'),
                          onTap: () => context.push(AppRoutes.feathers)),
                      const SettingsDivider(),
                      SettingsRow(
                          icon: Icons.person_add_alt_1_outlined,
                          title: tr('Найзаа урих'),
                          onTap: () => context.push(AppRoutes.invite)),
                    ]),
                    const SizedBox(height: 28),
                    SettingsSectionLabel(tr('Тусламж ба мэдээлэл')),
                    const SizedBox(height: 12),
                    SettingsCard(children: [
                      SettingsRow(
                          key: const ValueKey('settings-tour'),
                          icon: Icons.auto_awesome_outlined,
                          title: tr('Заавар үзэх'),
                          subtitle: tr('Шар шувуу аппыг танилцуулна'),
                          onTap: () {
                            ref.read(tourProvider.notifier).state = true;
                            context.go(AppRoutes.feed);
                          }),
                      const SettingsDivider(),
                      SettingsRow(
                          icon: Icons.help_outline,
                          title: tr('Тусламж'),
                          onTap: () =>
                              openAppPolicy(context, AppPolicy.support)),
                      const SettingsDivider(),
                      SettingsRow(
                          icon: Icons.privacy_tip_outlined,
                          title: tr('Нууцлалын бодлого'),
                          onTap: () =>
                              openAppPolicy(context, AppPolicy.privacy)),
                      const SettingsDivider(),
                      SettingsRow(
                          icon: Icons.description_outlined,
                          title: tr('Үйлчилгээний нөхцөл'),
                          onTap: () => openAppPolicy(context, AppPolicy.terms)),
                      const SettingsDivider(),
                      SettingsRow(
                          icon: Icons.article_outlined,
                          title: tr('Лицензүүд'),
                          onTap: () => showLicensePage(
                              context: context,
                              applicationName: 'Night Owl UB',
                              applicationVersion: '1.0.0')),
                      const SettingsDivider(),
                      // The build as well: testers are asked which one
                      // they have, and TestFlight builds share a version.
                      SettingsRow(
                          key: const ValueKey('settings-version'),
                          icon: Icons.account_tree_outlined,
                          title: tr('Хувилбар · Үнэгүй'),
                          value: '1.0.0${switch (build?.toString() ?? _buildLabel) {
                            '' => '',
                            final which => ' ($which)'
                          }}',
                          monospaceValue: true),
                    ]),
                    const SizedBox(height: 28),
                    // Буцаах боломжтой үйлдэл — secondary pill (DS-03)
                    OutlineButton(
                        label: _signingOut ? tr('Гарч байна…') : tr('Гарах##Sign out'),
                        icon: const Icon(Icons.logout, size: 20),
                        onPressed: _signingOut ? null : _signOut),
                    const SizedBox(height: 12),
                    TextButton.icon(
                        onPressed: () => context.push(AppRoutes.deleteAccount),
                        style: TextButton.styleFrom(
                            foregroundColor: AppColors.textSecondary,
                            minimumSize: const Size.fromHeight(48),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 14)),
                        icon:
                            const Icon(Icons.person_remove_outlined, size: 20),
                        label: Text(tr('Бүртгэл устгах'),
                            textAlign: TextAlign.center)),
                  ],
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// One of a few choices that stand side by side.
class _ChoiceTile extends StatelessWidget {
  final bool selected;
  final VoidCallback onTap;
  final Widget child;
  const _ChoiceTile(
      {super.key,
      required this.selected,
      required this.onTap,
      required this.child});

  @override
  Widget build(BuildContext context) => Semantics(
      button: true,
      selected: selected,
      child: Material(
          color: selected
              ? AppColors.silver.withValues(alpha: .08)
              : AppColors.bgBase,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadii.md),
              side: BorderSide(
                  width: selected ? 1.5 : 1,
                  color: selected ? AppColors.silver : AppColors.hairline)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
              onTap: onTap,
              child: Padding(padding: const EdgeInsets.all(10), child: child))));
}

/// Title and choices read the same in both languages, so whoever switched by
/// mistake finds the way back.
class _LanguageChooser extends StatelessWidget {
  final String selected;
  final ValueChanged<String> onChanged;
  const _LanguageChooser({required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Хэл · Language', style: AppTextStyles.h3),
        const SizedBox(height: 14),
        Row(children: [
          for (final (code, name) in const [
            ('mn', 'Монгол'),
            ('en', 'English')
          ]) ...[
            if (code == 'en') const SizedBox(width: 8),
            Expanded(
                child: _ChoiceTile(
                    key: ValueKey('language-$code'),
                    selected: selected == code,
                    onTap: () => onChanged(code),
                    child: Container(
                        constraints: const BoxConstraints(minHeight: 28),
                        alignment: Alignment.center,
                        child: Text(name,
                            textAlign: TextAlign.center,
                            style: AppTextStyles.labelLg.copyWith(
                                color: selected == code
                                    ? AppColors.silver
                                    : AppColors.textSecondary))))),
          ],
        ]),
      ]));
}

class _AppearanceChooser extends StatelessWidget {
  final ThemeMode selected;
  final ValueChanged<ThemeMode> onChanged;
  const _AppearanceChooser({required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr('Харагдах байдал'), style: AppTextStyles.h3),
        const SizedBox(height: 6),
        Text(tr('Өөрт эвтэйхэн горимоо сонгоорой.'),
            style: AppTextStyles.bodySm.copyWith(height: 1.45)),
        const SizedBox(height: 16),
        LayoutBuilder(builder: (context, constraints) {
          final options = [
            (ThemeMode.light, tr('Өдөр')),
            (ThemeMode.dark, tr('Шөнө')),
            (ThemeMode.system, tr('Систем')),
          ];
          final labelWidth = (constraints.maxWidth - 16) / 3 - 20;
          final stacked = options.any((option) {
            final painter = TextPainter(
                text: TextSpan(text: option.$2, style: AppTextStyles.labelLg),
                textScaler: MediaQuery.textScalerOf(context),
                textDirection: Directionality.of(context),
                maxLines: 1)
              ..layout();
            final doesNotFit = painter.width > labelWidth;
            painter.dispose();
            return doesNotFit;
          });
          return Wrap(spacing: 8, runSpacing: 8, children: [
            for (final option in options)
              SizedBox(
                  width: stacked
                      ? constraints.maxWidth
                      : (constraints.maxWidth - 16) / 3,
                  child: _ChoiceTile(
                      selected: selected == option.$1,
                      onTap: () => onChanged(option.$1),
                      child: stacked
                                      ? Row(children: [
                                          SizedBox(
                                              width: 64,
                                              child: _AppearancePreview(
                                                  mode: option.$1)),
                                          const SizedBox(width: 14),
                                          Expanded(
                                              child: Text(option.$2,
                                                  style:
                                                      AppTextStyles.labelLg)),
                                          if (selected == option.$1)
                                            Icon(Icons.check_circle_rounded,
                                                size: 20,
                                                color: AppColors.silver),
                                        ])
                                      : Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                              _AppearancePreview(
                                                  mode: option.$1),
                                              const SizedBox(height: 10),
                                              Text(option.$2,
                                                  textAlign: TextAlign.center,
                                                  style: AppTextStyles.labelLg
                                                      .copyWith(
                                                          color: selected ==
                                                                  option.$1
                                                              ? AppColors.silver
                                                              : AppColors
                                                                  .textSecondary)),
                                            ]))),
          ]);
        }),
        const SizedBox(height: 12),
        Text(tr('Систем горим төхөөрөмжийн тохиргоог дагана.'),
            style: AppTextStyles.bodySm.copyWith(height: 1.45)),
      ]));
}

/// Small previews make each appearance choice recognizable before selecting it.
class _AppearancePreview extends StatelessWidget {
  final ThemeMode mode;
  const _AppearancePreview({required this.mode});

  @override
  Widget build(BuildContext context) {
    final dark = mode == ThemeMode.dark;
    final surface = dark ? const Color(0xFF252C43) : const Color(0xFFE4E1EF);
    return ExcludeSemantics(
        child: Container(
            height: 48,
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadii.sm),
                color: dark ? AppColors.bgBaseDark : AppColors.bgElevatedLight,
                gradient: mode == ThemeMode.system
                    ? const LinearGradient(colors: [
                        AppColors.bgElevatedLight,
                        AppColors.bgElevatedLight,
                        AppColors.bgBaseDark,
                        AppColors.bgBaseDark,
                      ], stops: [
                        0,
                        .5,
                        .5,
                        1
                      ])
                    : null),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(
                    width: 7,
                    height: 7,
                    decoration: const BoxDecoration(
                        color: AppColors.accentStart, shape: BoxShape.circle)),
                const SizedBox(width: 4),
                Expanded(child: Container(height: 3, color: surface)),
              ]),
              const SizedBox(height: 6),
              Expanded(
                  child: Container(
                      decoration: BoxDecoration(
                          color: surface,
                          borderRadius: BorderRadius.circular(4)),
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: Container(
                          width: 15,
                          height: 4,
                          decoration: BoxDecoration(
                              color: AppColors.accentStart,
                              borderRadius: BorderRadius.circular(3))))),
            ])));
  }
}

// ─────────────────────────────────────────────────────────────
//  Profile glance card
// ─────────────────────────────────────────────────────────────
class _ProfileCard extends StatelessWidget {
  final UserProfile? profile;
  final VoidCallback onTap;
  const _ProfileCard({required this.profile, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = profile;
    final name = (p?.name?.trim().isNotEmpty ?? false)
        ? p!.name!.trim()
        : (p?.username ?? tr('Профайл'));
    final username = p?.username?.trim().replaceFirst(RegExp(r'^@+'), '');
    final sub = username != null && username.isNotEmpty
        ? '@$username'
        : tr('Мэдээллээ шинэчлэх');
    final avatarUrl = p?.avatarUrl;

    return Material(
      color: AppColors.bgElevated,
      borderRadius: BorderRadius.circular(AppRadii.lg),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        child: Container(
          padding: const EdgeInsets.all(18),
          child: Row(
            children: [
              // Keep the person's image inside the reference violet ring.
              Container(
                width: 64,
                height: 64,
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [AppColors.silver, AppColors.accentStart],
                  ),
                ),
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.bgBase,
                  ),
                  padding: const EdgeInsets.all(2),
                  child: AppAvatar(imageUrl: avatarUrl, size: 55),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.h2.copyWith(height: 1.25),
                    ),
                    if (sub.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.bodySm
                            .copyWith(color: AppColors.textSecondary),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              // 'LIVE' pill байсан нь худал (жинхэнэ live төлөвтэй холбоогүй) —
              // "Профайл засах" гэдгийг илэрхийлсэн саармаг chevron-оор солив.
              Icon(AppIcons.forward, color: AppColors.textTertiary, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProfileCardSkeleton extends StatelessWidget {
  const _ProfileCardSkeleton();
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.bgElevated,
        boxShadow: AppColors.shadowSoft,
        borderRadius: BorderRadius.circular(AppRadii.lg),
      ),
      child: Row(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppColors.bgSurface,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  height: 14,
                  width: 120,
                  decoration: BoxDecoration(
                    color: AppColors.bgSurface,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  height: 11,
                  width: 180,
                  decoration: BoxDecoration(
                    color: AppColors.bgSurface,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Under the push row: whether this phone's token reached the server. A
/// failed registration is retried by tapping the line.
class _PushStatusLine extends StatelessWidget {
  final bool failed;
  final VoidCallback onRetry;
  const _PushStatusLine({required this.failed, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final color = failed ? AppColors.danger : AppColors.success;
    // Same rule as SettingsRow: no icon column at larger text sizes.
    final largeText = MediaQuery.sizeOf(context).width < 380 &&
        MediaQuery.textScalerOf(context).scale(14) > 19;
    final line = Padding(
      padding: EdgeInsets.fromLTRB(largeText ? 10 : 58, 0, 10, 12),
      child: Row(children: [
        Icon(
            failed
                ? Icons.error_outline_rounded
                : Icons.check_circle_outline_rounded,
            size: 15,
            color: color),
        const SizedBox(width: 6),
        Expanded(
            child: Text(
                failed
                    ? tr('Бүртгэж чадсангүй. Дарж дахин оролдоно уу.')
                    : tr('Энэ утас бүртгэгдсэн'),
                style:
                    AppTextStyles.bodySm.copyWith(color: color, height: 1.45))),
      ]),
    );
    if (!failed) return line;
    return Semantics(
        button: true,
        child: Material(
            color: Colors.transparent,
            child: InkWell(
                onTap: onRetry,
                borderRadius: BorderRadius.circular(AppRadii.md),
                child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: Align(
                        alignment: Alignment.topLeft,
                        heightFactor: 1,
                        child: line)))));
  }
}
