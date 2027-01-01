import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/dark_system_ui.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/night_city.dart';
import '../../../core/widgets/night_owl_brand.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/router/app_router.dart';
import '../../profile/services/account_deletion_service.dart';
import '../widgets/auth_ui.dart';
import '../widgets/auth_provider_options.dart';
import '../services/auth_provider_settings.dart';
import '../services/waiting_code.dart';
import '../../../core/l10n/tr.dart';
import '../../../core/widgets/language_button.dart';

class AuthLandingScreen extends StatefulWidget {
  final AccountDeletionService? deletionService;
  const AuthLandingScreen({super.key, this.deletionService});

  @override
  State<AuthLandingScreen> createState() => _AuthLandingScreenState();
}

class _AuthLandingScreenState extends State<AuthLandingScreen> {
  bool _gLoading = false;
  bool _aLoading = false;
  bool _hasPendingDeletion = false;

  /// The address whose code was not typed yet.
  String? _waiting;
  bool get _authBusy => _gLoading || _aLoading;

  @override
  void initState() {
    super.initState();
    _restoreDeletionReceipt();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Asked again when the pages over this one are left: the one for the code
    // may have been among them.
    if (ModalRoute.isCurrentOf(context) ?? true) _restoreWaitingCode();
  }

  Future<void> _restoreWaitingCode() async {
    final address = await WaitingCode.address();
    if (mounted && address != _waiting) setState(() => _waiting = address);
  }

  Future<void> _restoreDeletionReceipt() async {
    try {
      final service = widget.deletionService ?? AccountDeletionService();
      await service.restorePendingReceipts();
      if (mounted) {
        setState(() => _hasPendingDeletion = service.pendingOwnerId != null);
      }
    } catch (_) {
      // A failed local receipt lookup must not interrupt sign-in or expose
      // capability/owner details. The deletion page can retry secure storage.
    }
  }

  Future<void> _googleSignIn() async {
    if (_authBusy) return;
    setState(() => _gLoading = true);
    try {
      await signInWithGoogle(settings: AuthProviderSettingsScope.of(context));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(error is AuthProviderCheckFailure
                ? error.message
                : tr('Google-ээр нэвтрэхэд алдаа гарлаа. Дахин оролдоно уу.'))));
      }
    } finally {
      if (mounted) setState(() => _gLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) => DarkSystemUi(
        // Night in both themes, like the intro.
        child: Theme(
          data: AppTheme.dark,
          child: Scaffold(
            backgroundColor: AppColors.bgBaseDark,
            body: Stack(children: [
              const Positioned.fill(child: NightCity()),
              SafeArea(
                child: LayoutBuilder(
                  builder: (context, box) => SingleChildScrollView(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: box.maxHeight),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            // Never less city than this over the words.
                            padding: EdgeInsets.fromLTRB(AppSpacing.page,
                                AppSpacing.x6, AppSpacing.page, box.maxHeight * .24),
                            child: const Row(children: [
                              Expanded(
                                  child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerLeft,
                                      child:
                                          NightOwlBrand(size: 28, onDark: true))),
                              LanguageButton(),
                            ]),
                          ),
                          NightCityWords(
                            child: Padding(
                              padding: AppSpacing.pageH,
                              child: _welcome(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ]),
          ),
        ),
      );

  Widget _welcome(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr('Оройн газрууд.\nӨөрийн хүмүүс.'),
              textScaler: MediaQuery.textScalerOf(context)
                  .clamp(maxScaleFactor: 1.2),
              style: AppTextStyles.displayLg
                  .copyWith(color: AppColors.textPrimaryDark, height: 1.1)),
          const SizedBox(height: AppSpacing.x3),
          Text(tr('Үнэгүй бүртгэл. Үнэгүй хэрэглээ.'),
              style: AppTextStyles.bodyLg
                  .copyWith(color: AppColors.textSecondaryDark)),
          const SizedBox(height: AppSpacing.x6),
          // Signing in asks for the code, and the password is not kept.
          if (_waiting case final address?) ...[
            Material(
              color: AppColors.bgSurfaceDark,
              borderRadius: AppRadii.mdR,
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                key: const ValueKey('waiting-code'),
                contentPadding: const EdgeInsets.only(left: AppSpacing.x4),
                leading: const Icon(Icons.mark_email_read_outlined),
                title: Text(tr('Имэйлээ баталгаажуулах')),
                subtitle: Text(address,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: IconButton(
                    key: const ValueKey('waiting-code-close'),
                    tooltip: tr('Хаах'),
                    icon: const Icon(AppIcons.close),
                    onPressed: () {
                      WaitingCode.forget().ignore();
                      setState(() => _waiting = null);
                    }),
                onTap: _authBusy
                    ? null
                    : () => context.push(AppRoutes.login, extra: address),
              ),
            ),
            const SizedBox(height: AppSpacing.x3),
          ],
          GradientButton(
              label: tr('Шинээр бүртгүүлэх'),
              trailing: const Icon(Icons.arrow_forward_rounded,
                  color: Colors.white, size: 19),
              onPressed:
                  _authBusy ? null : () => context.push(AppRoutes.register)),
          AuthProviderOptions(
              enabled: !_authBusy,
              googleButton: OutlinedButton(
                  onPressed: _authBusy ? null : _googleSignIn,
                  style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.textPrimaryDark,
                      minimumSize: const Size.fromHeight(52)),
                  child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (_gLoading)
                          OwlLoading(
                              size: 24,
                              compact: true,
                              message: tr('Google-ээр нэвтэрч байна'))
                        else
                          const GoogleMark(),
                        const SizedBox(width: 10),
                        Flexible(
                            child: Text(_gLoading
                                ? tr('Түр хүлээнэ үү...')
                                : tr('Google-ээр үргэлжлүүлэх'))),
                      ])),
              appleButton: AppleSignInButton(
                  onDark: true,
                  enabled: !_authBusy,
                  onBusyChanged: (busy) {
                    if (mounted) setState(() => _aLoading = busy);
                  })),
          const SizedBox(height: AppSpacing.x2),
          TextButton(
              onPressed: _authBusy ? null : () => context.push(AppRoutes.login),
              child: Text(tr('Имэйлээр нэвтрэх'))),
          TextButton.icon(
              onPressed: _authBusy ? null : () => context.go(AppRoutes.explore),
              // "Газрууд" tab-ын icon (DS-09)
              icon: const Icon(AppIcons.venue),
              label: Text(tr('Бүртгэлгүйгээр газрууд үзэх'))),
          if (_hasPendingDeletion)
            TextButton.icon(
                key: const ValueKey('auth-deletion-recovery'),
                onPressed: _authBusy
                    ? null
                    : () => context.push(AppRoutes.deleteAccount),
                icon: const Icon(Icons.restore_rounded),
                label: Text(tr('Өмнөх устгалын төлөвийг шалгах'))),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.x3),
            child: Text(tr('18+ · Хүндэтгэлтэй хамтын орчин'),
                textAlign: TextAlign.center,
                style: AppTextStyles.caption
                    .copyWith(color: AppColors.textSecondaryDark)),
          ),
        ],
      );
}
