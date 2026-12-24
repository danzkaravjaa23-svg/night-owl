import 'package:flutter/material.dart';
import '../../../core/utils/auth_return.dart';
import '../../../core/services/supabase_service.dart' show passwordJustReset;
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/night_owl_brand.dart';
import '../../../core/router/app_router.dart';
import '../widgets/auth_ui.dart';
import '../widgets/auth_provider_options.dart';
import '../services/auth_provider_settings.dart';
import '../services/last_sign_in.dart';
import '../../../core/services/push_service.dart';
import '../../../core/l10n/tr.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  @override
  void initState() {
    super.initState();
    // Нууц үг сая солигдсон бол — шинэ нууц үгээрээ нэвтрэхийг сануулна
    if (passwordJustReset) {
      passwordJustReset = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              tr('Нууц үг амжилттай шинэчлэгдлээ. Шинэ нууц үгээрээ нэвтэрнэ үү.')),
          backgroundColor: const Color(0xFF1E8E5A),
          duration: const Duration(seconds: 6),
        ));
      });
    }
  }

  final _emailCtrl = TextEditingController();
  final _pwCtrl = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  // Гар дээрх "Дараах" товч талбараас талбар руу шилжүүлнэ
  final _pwFocus = FocusNode();
  bool _showPw = false;
  bool _loading = false;
  bool _gLoading = false;
  bool _aLoading = false;
  bool get _authBusy => _loading || _gLoading || _aLoading;
  String? _error;
  bool _unconfirmed = false; // the address: its mail can be sent again

  @override
  void dispose() {
    _emailCtrl.dispose();
    _pwCtrl.dispose();
    _pwFocus.dispose();
    super.dispose();
  }

  // Back — шууд URL-ээр орж ирсэн үед pop хийх юмгүй тул landing руу
  void _back() {
    if (_authBusy) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(AppRoutes.authLanding);
    }
  }

  Future<void> _signIn() async {
    final destination = AuthReturn.destination;
    // Enter дарж давхар илгээхээс сэргийлнэ
    if (_authBusy) return;
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _loading = true;
      _error = null;
      _unconfirmed = false;
    });

    try {
      // Хуучин session-ийг бүрэн цэвэрлэж байж шинээр нэвтрэх
      // (өөр хаягаар солих үед хуучин нь үлдэхээс сэргийлнэ)
      if (Supabase.instance.client.auth.currentUser != null) {
        await unregisterPushDevice();
        await Supabase.instance.client.auth.signOut();
      }
      await LastSignIn.trying('email');
      final res = await Supabase.instance.client.auth.signInWithPassword(
        email: _emailCtrl.text.trim(),
        password: _pwCtrl.text,
      );
      if (!mounted) return;
      if (res.session == null) {
        setState(() =>
            _error = tr('Нэвтрэх боломжгүй. Имэйл баталгаажаагүй байж магадгүй.'));
        return;
      }
      context.go(destination);
    } on AuthException catch (e) {
      if (!mounted) return;
      // Supabase-ийн тодорхой алдааг ойлгомжтой болгох
      final m = e.message.toLowerCase();
      setState(() {
        if (m.contains('invalid login') || m.contains('credentials')) {
          _error = tr('Имэйл эсвэл нууц үг буруу байна.');
        } else if (m.contains('email not confirmed') || m.contains('confirm')) {
          _error = tr('Имэйл хаягаа баталгаажуулаагүй байна.');
          _unconfirmed = true;
        } else if (m.contains('rate limit') || m.contains('too many')) {
          _error = tr('Хэт олон оролдлого. Түр хүлээгээд дахин оролдоно уу.');
        } else {
          _error = tr('Нэвтрэхэд алдаа гарлаа. Дахин оролдоно уу.');
        }
      });
    } catch (e) {
      if (mounted) {
        setState(
            () => _error = tr('Нэвтрэхэд алдаа гарлаа. Сүлжээгээ шалгана уу.'));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _sendMailAgain() async {
    if (_authBusy) return;
    setState(() => _loading = true);
    var said = tr('Захидлыг дахин илгээлээ. Спам хавтсаа ч шалгаарай.');
    try {
      await signUpWithEmail(_emailCtrl.text, _pwCtrl.text);
    } catch (_) {
      said = tr('Илгээж чадсангүй. Минутын дараа дахин оролдоно уу.');
    }
    if (!mounted) return;
    setState(() => _loading = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(said)));
  }

  // Google OAuth — web дээр бүтэн хуудас redirect хийнэ
  Future<void> _googleSignIn() async {
    if (_authBusy) return;
    setState(() {
      _gLoading = true;
      _error = null;
      _unconfirmed = false;
    });
    try {
      await signInWithGoogle(settings: AuthProviderSettingsScope.of(context));
    } catch (error) {
      if (mounted) {
        setState(() => _error = error is AuthProviderCheckFailure
            ? error.message
            : tr('Google-ээр нэвтрэхэд алдаа гарлаа. Дахин оролдоно уу.'));
      }
    } finally {
      if (mounted) setState(() => _gLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      body: Stack(
        children: [
          // ── Futurist Nightscape aura ──
          const AuthAura(),
          // The glass sheet docks to the screen edge; its footer pads itself
          // above the home indicator instead.
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                // ── Дээд hero (~30%) — back chip + owl mini + мэндчилгээ ──
                // GlassBack-ийн 44px хүрэх талбар дотор 40px диск — 18/8
                // зайгаар диск хуучин байрандаа (20px gutter) үлдэнэ.
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
                  child: Align(
                      alignment: Alignment.centerLeft,
                      child: GlassBack(onTap: _back)),
                ),
                const SizedBox(height: 16),
                AuthEntrance(
                  child: Column(children: [
                    const NightOwlMark(size: 56),
                    const SizedBox(height: 12),
                    Text(tr('Тавтай морил'), style: AppTextStyles.h1),
                    const SizedBox(height: 6),
                    Padding(
                      padding: AppSpacing.pageH,
                      child: Text(tr('Бүртгэлтэй имэйл, нууц үгээрээ нэвтэрнэ үү.'),
                          textAlign: TextAlign.center,
                          style: AppTextStyles.bodyMd
                              .copyWith(color: AppColors.textSecondary)),
                    ),
                  ]),
                ),
                const SizedBox(height: 22),

                // ── Доод (~70%) — шилэн bottom-sheet: форм + CTA + Google ──
                Expanded(
                  child: AuthEntrance(
                    index: 1,
                    child: _GlassSheet(
                      child: Column(
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(20, 22, 20, 8),
                              child: Form(
                                key: _formKey,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    // Email
                                    AuthEntrance(
                                      index: 2,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          FieldLabel(tr('Имэйл')),
                                          const SizedBox(height: 8),
                                          TextFormField(
                                            enabled: !_authBusy,
                                            controller: _emailCtrl,
                                            keyboardType:
                                                TextInputType.emailAddress,
                                            autofillHints: const [
                                              AutofillHints.username,
                                              AutofillHints.email
                                            ],
                                            style: authFieldStyle,
                                            textInputAction:
                                                TextInputAction.next,
                                            onFieldSubmitted: (_) =>
                                                _pwFocus.requestFocus(),
                                            decoration: authInputDec(
                                                hint: 'name@email.com',
                                                icon:
                                                    Icons.mail_outline_rounded),
                                            validator: (v) => v!.contains('@')
                                                ? null
                                                : tr('Имэйл хаяг буруу байна'),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 18),

                                    // Password
                                    AuthEntrance(
                                      index: 3,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          FieldLabel(tr('Нууц үг')),
                                          const SizedBox(height: 8),
                                          TextFormField(
                                            enabled: !_authBusy,
                                            controller: _pwCtrl,
                                            focusNode: _pwFocus,
                                            obscureText: !_showPw,
                                            autofillHints: const [
                                              AutofillHints.password
                                            ],
                                            style: authFieldStyle,
                                            textInputAction:
                                                TextInputAction.done,
                                            onFieldSubmitted: (_) => _signIn(),
                                            decoration: authInputDec(
                                              hint: tr('Нууц үгээ бичнэ үү'),
                                              icon: Icons.lock_outline_rounded,
                                              suffix: IconButton(
                                                tooltip: _showPw
                                                    ? tr('Нууц үгийг нуух')
                                                    : tr('Нууц үгийг харуулах'),
                                                onPressed: () => setState(
                                                    () => _showPw = !_showPw),
                                                icon: Icon(
                                                  _showPw
                                                      ? Icons
                                                          .visibility_off_outlined
                                                      : Icons
                                                          .visibility_outlined,
                                                  color: AppColors.textTertiary,
                                                  size: 20,
                                                ),
                                              ),
                                            ),
                                            // Нэвтрэхэд зөвхөн хоосон эсэхийг шалгана —
                                            // хуучин богино нууц үгтэй хэрэглэгчийг түгжихгүй
                                            validator: (v) => v!.isNotEmpty
                                                ? null
                                                : tr('Нууц үгээ оруулна уу'),
                                          ),
                                        ],
                                      ),
                                    ),

                                    if (_error != null) ...[
                                      const SizedBox(height: 16),
                                      AuthErrorBox(_error!),
                                    ],
                                    if (_unconfirmed)
                                      TextButton(
                                        key: const ValueKey(
                                            'resend-confirmation'),
                                        onPressed:
                                            _authBusy ? null : _sendMailAgain,
                                        child: Text(
                                            tr('Баталгаажуулах захидлыг дахин авах')),
                                      ),

                                    const SizedBox(height: 6),
                                    AuthEntrance(
                                      index: 4,
                                      child: Align(
                                        alignment: Alignment.centerRight,
                                        // Хүрэх талбай 44px-ээс багагүй, уншигдах хэмжээ
                                        child: TextButton(
                                          onPressed: _authBusy
                                              ? null
                                              : () => context.push(
                                                  AppRoutes.forgotPassword),
                                          style: TextButton.styleFrom(
                                            minimumSize: const Size(0, 44),
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 12, vertical: 12),
                                          ),
                                          child: Text(tr('Нууц үг мартсан уу?'),
                                              style: AppTextStyles.bodySm
                                                  .copyWith(
                                                      color: AppColors.neonCyan,
                                                      fontWeight:
                                                          FontWeight.w600)),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 14),

                                    AuthEntrance(
                                      index: 5,
                                      child: GradientButton(
                                        label: _loading
                                            ? tr('Нэвтэрч байна...')
                                            : tr('Нэвтрэх'),
                                        onPressed: _authBusy ? null : _signIn,
                                        trailing: _loading
                                            ? const BtnSpinner()
                                            : const Icon(
                                                Icons.arrow_forward_rounded,
                                                color: Colors.white,
                                                size: 19),
                                      ),
                                    ),
                                    AuthProviderOptions(
                                        showDivider: true,
                                        enabled: !_authBusy,
                                        googleButton: AuthEntrance(
                                          index: 7,
                                          child: _GhostBtn(
                                            label: _gLoading
                                                ? tr('Түр хүлээнэ үү...')
                                                : tr('Google-ээр үргэлжлүүлэх'),
                                            leading: _gLoading
                                                ? const BtnSpinner()
                                                : const GoogleMark(),
                                            onTap: _authBusy
                                                ? null
                                                : _googleSignIn,
                                          ),
                                        ),
                                        appleButton: AppleSignInButton(
                                            enabled: !_authBusy,
                                            onBusyChanged: (busy) {
                                              if (mounted) {
                                                setState(
                                                    () => _aLoading = busy);
                                              }
                                            })),
                                    const SizedBox(height: 12),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          // Footer — sheet-ийн доод захад бэхлэгдсэн
                          Padding(
                            padding: EdgeInsets.fromLTRB(20, 6, 20,
                                16 + MediaQuery.paddingOf(context).bottom),
                            child: Wrap(
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(tr('Шинэ хэрэглэгч үү? '),
                                    style: AppTextStyles.bodyMd.copyWith(
                                        color: AppColors.textSecondary)),
                                TextButton(
                                  onPressed: _authBusy
                                      ? null
                                      : () => swapAuthPage(
                                          context, AppRoutes.register),
                                  child: Text(tr('Бүртгүүлэх'),
                                      style: AppTextStyles.labelLg
                                          .copyWith(color: AppColors.neonCyan)),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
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

// ───────────────────────── login-only UI bits ─────────────────────────

/// Шилэн bottom-sheet бүрхүүл — дээд radius 28, bgElevated @0.85.
class _GlassSheet extends StatelessWidget {
  final Widget child;
  const _GlassSheet({required this.child});

  static const List<BoxShadow> _lightShadow = [
    BoxShadow(color: Color(0x1F1A0B2E), blurRadius: 30, offset: Offset(0, 12)),
    BoxShadow(color: Color(0x0F1A0B2E), blurRadius: 8, offset: Offset(0, 3)),
  ];

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: AppColors.bgElevated.withValues(alpha: 0.85),
          borderRadius:
              const BorderRadius.vertical(top: Radius.circular(AppRadii.xl)),
          // Цайвар горимд хар 55% сүүдэр бохир харагдах тул зөөлөн ягаан сүүдэр
          boxShadow: AppColors.isDarkMode ? AppColors.shadowDock : _lightShadow,
        ),
        child: ClipRRect(
          borderRadius:
              const BorderRadius.vertical(top: Radius.circular(AppRadii.xl)),
          child: child,
        ),
      );
}

/// Pill хэлбэрт glass outline товч (Google г.м хоёрдогч үйлдэл).
class _GhostBtn extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final Widget? leading;
  const _GhostBtn({required this.label, required this.onTap, this.leading});

  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(minHeight: 52),
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: AppColors.bgSurface,
            borderRadius: BorderRadius.circular(AppRadii.pill),
          ),
          child: TextButton(
            onPressed: onTap,
            // Pill долгионыг theme өгнө (DS-03)
            style: TextButton.styleFrom(
              foregroundColor: AppColors.textPrimary,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (leading != null) ...[leading!, const SizedBox(width: 10)],
                Flexible(
                    child: Text(label,
                        textAlign: TextAlign.center,
                        style: AppTextStyles.btn
                            .copyWith(fontWeight: FontWeight.w600))),
              ],
            ),
          ),
        ),
      );
}
