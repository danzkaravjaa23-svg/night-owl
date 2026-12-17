import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/router/app_router.dart';
import '../../../core/widgets/policy_links.dart';
import '../../../core/utils/auth_callback.dart';
import '../../../core/constants/community_rules.dart';
import '../widgets/auth_ui.dart';
import '../widgets/auth_provider_options.dart';
import '../services/auth_provider_settings.dart';

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _pwCtrl = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  // Гар дээрх "Дараах" товч талбараас талбар руу шилжүүлнэ
  final _emailFocus = FocusNode();
  final _pwFocus = FocusNode();
  bool _agreedTos = false;
  bool _showPw = false;
  bool _loading = false;
  bool _gLoading = false;
  bool _aLoading = false;
  bool get _authBusy => _loading || _gLoading || _aLoading;
  bool _sent = false; // и-мэйл баталгаажуулалт илгээгдсэн эсэх
  String? _error;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _pwCtrl.dispose();
    _emailFocus.dispose();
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

  // Нэвтрэх рүү — pop боломжгүй бол login руу шууд очно
  void _toLogin() {
    if (_authBusy) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(AppRoutes.login);
    }
  }

  Future<void> _register() async {
    // Enter дарж давхар илгээхээс сэргийлнэ
    if (_authBusy) return;
    if (!_formKey.currentState!.validate()) return;
    if (!_agreedTos) {
      setState(() =>
          _error = '18+ нас болон үйлчилгээний нөхцөлийг баталгаажуулна уу');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final res = await Supabase.instance.client.auth.signUp(
        email: _emailCtrl.text.trim(),
        password: _pwCtrl.text,
        // The confirmation link opens the app, which finishes sign-in.
        emailRedirectTo: oauthRedirectUrl(isWeb: kIsWeb, baseUri: Uri.base),
        data: {
          'full_name': _nameCtrl.text.trim(),
          ...CommunityRules.acceptance(DateTime.now()),
        },
      );
      if (!mounted) return;
      if (res.user == null) {
        // Давхардсан и-мэйл г.м — Supabase обфускацилсан хариу буцаадаг
        setState(() => _error =
            'Бүртгэл үүсгэж чадсангүй. Энэ и-мэйл бүртгэлтэй байж магадгүй.');
      } else if (res.session == null) {
        // И-мэйл баталгаажуулалт идэвхтэй — нэвтрээгүй тул setup руу оруулахгүй
        setState(() => _sent = true);
      } else {
        context.go(AppRoutes.setup);
      }
    } on AuthException catch (e) {
      if (!mounted) return;
      final m = e.message.toLowerCase();
      setState(() {
        if (m.contains('already registered') || m.contains('already exists')) {
          _error = 'Энэ и-мэйл хаяг аль хэдийн бүртгэлтэй байна.';
        } else if (m.contains('password')) {
          _error = 'Нууц үг хэтэрхий сул байна. Өөр нууц үг сонгоно уу.';
        } else if (m.contains('rate limit') || m.contains('too many')) {
          _error = 'Хэт олон оролдлого. Түр хүлээгээд дахин оролдоно уу.';
        } else {
          _error = 'Бүртгэхэд алдаа гарлаа. Дахин оролдоно уу.';
        }
      });
    } catch (e) {
      // Сүлжээний алдаа зэрэг — чимээгүй унагаахгүй
      if (mounted) {
        setState(
            () => _error = 'Бүртгэхэд алдаа гарлаа. Сүлжээгээ шалгана уу.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // Google OAuth — web дээр бүтэн хуудас redirect хийнэ
  Future<void> _googleSignIn() async {
    if (_authBusy) return;
    setState(() {
      _gLoading = true;
      _error = null;
    });
    try {
      await signInWithGoogle(settings: AuthProviderSettingsScope.of(context));
    } catch (error) {
      if (mounted) {
        setState(() => _error = error is AuthProviderCheckFailure
            ? error.message
            : 'Google-ээр нэвтрэхэд алдаа гарлаа. Дахин оролдоно уу.');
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
          // ── Futurist Nightscape aura — login-той ижил гэр бүл ──
          const AuthAura(),
          // The glass sheet docks to the screen edge; its footer pads itself
          // above the home indicator instead.
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                // ── Дээд hero (~30%) — back chip + glyph + гарчиг ──
                // GlassBack-ийн 44px хүрэх талбар дотор 40px диск — 18/8
                // зайгаар диск хуучин байрандаа (20px gutter) үлдэнэ.
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
                  child: Row(children: [
                    GlassBack(onTap: _back),
                    const Spacer(),
                    Text('NIGHT OWL',
                        style: AppTextStyles.monoSm.copyWith(
                            letterSpacing: 3, color: AppColors.textTertiary)),
                    const Spacer(),
                    const SizedBox(width: 44),
                  ]),
                ),
                const SizedBox(height: 14),
                AuthEntrance(
                  child: Column(children: [
                    if (MediaQuery.sizeOf(context).height -
                            MediaQuery.viewInsetsOf(context).bottom >=
                        600) ...[
                      const _RegisterGlyph(),
                      const SizedBox(height: 12),
                    ],
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Column(children: [
                        Text('Night Owl-д нэгдээрэй',
                            textAlign: TextAlign.center,
                            style: AppTextStyles.h1),
                        const SizedBox(height: 6),
                        Text(
                            'Үнэгүй бүртгэлээ үүсгээд, газраа олж, мөчөө хуваалц.',
                            textAlign: TextAlign.center,
                            style: AppTextStyles.bodyMd
                                .copyWith(color: AppColors.textSecondary)),
                      ]),
                    ),
                  ]),
                ),
                const SizedBox(height: 18),

                // ── Доод (~70%) — шилэн bottom-sheet: форм / sent + footer ──
                Expanded(
                  child: AuthEntrance(
                    index: 2,
                    child: _GlassSheet(
                      child: Column(
                        children: [
                          Expanded(
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 250),
                              switchInCurve: Curves.easeOut,
                              child: _sent ? _sentView() : _formView(),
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
                                Text('Бүртгэлтэй юу? ',
                                    style: AppTextStyles.bodyMd.copyWith(
                                        color: AppColors.textSecondary)),
                                TextButton(
                                  onPressed: _authBusy ? null : _toLogin,
                                  child: Text('Нэвтрэх',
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

  // ── И-мэйл баталгаажуулах хүсэлт илгээгдсэн үеийн дэлгэц (sheet дотор) ──
  Widget _sentView() => Center(
        key: const ValueKey('sent'),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppColors.success.withValues(alpha: 0.14),
                  boxShadow: [
                    BoxShadow(
                        color: AppColors.success.withValues(alpha: 0.25),
                        blurRadius: 36,
                        spreadRadius: -6)
                  ],
                ),
                child: Icon(Icons.mark_email_read_outlined,
                    color: AppColors.success, size: 40),
              ),
              const SizedBox(height: 24),
              Text('И-мэйлээ шалгаарай',
                  style: AppTextStyles.h1, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              Text(
                  '${_emailCtrl.text.trim()} хаяг руу баталгаажуулах холбоос илгээлээ. '
                  'Холбоос дээр дараад бүртгэлээ баталгаажуулна уу.',
                  style: AppTextStyles.bodyMd
                      .copyWith(color: AppColors.textSecondary, height: 1.5),
                  textAlign: TextAlign.center),
              const SizedBox(height: 36),
              GradientButton(
                label: 'Нэвтрэх рүү очих',
                onPressed: _toLogin,
              ),
            ],
          ),
        ),
      );

  // ── Бүртгэлийн үндсэн форм — sheet дотор гүйлгэгдэнэ ──
  Widget _formView() => SingleChildScrollView(
        key: const ValueKey('form'),
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 8),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AuthEntrance(
                index: 3,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const FieldLabel('Нэр'),
                      const SizedBox(height: 8),
                      TextFormField(
                        enabled: !_authBusy,
                        controller: _nameCtrl,
                        autofillHints: const [AutofillHints.name],
                        style: authFieldStyle,
                        textInputAction: TextInputAction.next,
                        onFieldSubmitted: (_) => _emailFocus.requestFocus(),
                        decoration: authInputDec(
                            hint: 'Чиний нэр',
                            icon: Icons.person_outline_rounded),
                        validator: (v) =>
                            v!.trim().isNotEmpty ? null : 'Заавал бөглөнө',
                      ),
                    ]),
              ),
              const SizedBox(height: 18),
              AuthEntrance(
                index: 4,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const FieldLabel('И-мэйл'),
                      const SizedBox(height: 8),
                      TextFormField(
                        enabled: !_authBusy,
                        controller: _emailCtrl,
                        focusNode: _emailFocus,
                        keyboardType: TextInputType.emailAddress,
                        autofillHints: const [
                          AutofillHints.newUsername,
                          AutofillHints.email
                        ],
                        style: authFieldStyle,
                        textInputAction: TextInputAction.next,
                        onFieldSubmitted: (_) => _pwFocus.requestFocus(),
                        decoration: authInputDec(
                            hint: 'name@email.com',
                            icon: Icons.mail_outline_rounded),
                        validator: (v) =>
                            v!.contains('@') ? null : 'И-мэйл хаяг буруу байна',
                      ),
                    ]),
              ),
              const SizedBox(height: 18),
              AuthEntrance(
                index: 5,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const FieldLabel('Нууц үг'),
                      const SizedBox(height: 8),
                      TextFormField(
                        enabled: !_authBusy,
                        controller: _pwCtrl,
                        focusNode: _pwFocus,
                        obscureText: !_showPw,
                        autofillHints: const [AutofillHints.newPassword],
                        style: authFieldStyle,
                        textInputAction: TextInputAction.done,
                        onFieldSubmitted: (_) => _register(),
                        decoration: authInputDec(
                          hint: '••••••••',
                          icon: Icons.lock_outline_rounded,
                          suffix: IconButton(
                            tooltip: _showPw
                                ? 'Нууц үгийг нуух'
                                : 'Нууц үгийг харуулах',
                            onPressed: () => setState(() => _showPw = !_showPw),
                            icon: Icon(
                              _showPw
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              color: AppColors.textTertiary,
                              size: 20,
                            ),
                          ),
                        ),
                        validator: (v) => v!.length >= kPasswordMinLength
                            ? null
                            : 'Хамгийн багадаа $kPasswordMinLength тэмдэгт',
                      ),
                    ]),
              ),
              const SizedBox(height: 22),
              AuthEntrance(
                index: 6,
                child: Material(
                    color: Colors.transparent,
                    child: CheckboxListTile(
                      key: const ValueKey('register-community-agreement'),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(
                          'Би 18 нас хүрсэн бөгөөд үйлчилгээний нөхцөл, нууцлалын бодлогыг зөвшөөрч байна.',
                          style: AppTextStyles.bodySm),
                      value: _agreedTos,
                      onChanged: _authBusy
                          ? null
                          : (value) =>
                              setState(() => _agreedTos = value == true),
                    )),
              ),
              const PolicyLinks(),
              if (_error != null) ...[
                const SizedBox(height: 16),
                AuthErrorBox(_error!),
              ],
              const SizedBox(height: 24),
              AuthEntrance(
                index: 7,
                child: GradientButton(
                  label: _loading ? 'Бүртгэж байна...' : 'Бүртгэл үүсгэх',
                  onPressed: _authBusy ? null : _register,
                  trailing: _loading
                      ? const BtnSpinner()
                      : const Icon(Icons.arrow_forward_rounded,
                          color: Colors.white, size: 19),
                ),
              ),
              AuthProviderOptions(
                  showDivider: true,
                  enabled: !_authBusy,
                  googleButton: AuthEntrance(
                    index: 9,
                    child: _GhostBtn(
                      label: _gLoading
                          ? 'Түр хүлээнэ үү...'
                          : 'Google-ээр үргэлжлүүлэх',
                      leading:
                          _gLoading ? const BtnSpinner() : const GoogleMark(),
                      onTap: _authBusy ? null : _googleSignIn,
                    ),
                  ),
                  appleButton: AppleSignInButton(
                      enabled: !_authBusy,
                      onBusyChanged: (busy) {
                        if (mounted) setState(() => _aLoading = busy);
                      })),
              const SizedBox(height: 12),
            ],
          ),
        ),
      );
}

// ───────────────────────── register-only UI bits ─────────────────────────

/// Шилэн bottom-sheet бүрхүүл — дээд radius 28, bgElevated @0.85, grabber.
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
          child: Column(children: [
            const SizedBox(height: 10),
            // Grabber — bottom-sheet мэдрэмж
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                  color: AppColors.hairline2,
                  borderRadius: BorderRadius.circular(AppRadii.pill)),
            ),
            Expanded(child: child),
          ]),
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

class _RegisterGlyph extends StatelessWidget {
  const _RegisterGlyph();
  @override
  Widget build(BuildContext context) => Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(
          gradient: AppColors.accentGradient,
          borderRadius: BorderRadius.circular(AppRadii.lg),
          boxShadow: [
            BoxShadow(
                color: AppColors.accentStart.withValues(alpha: 0.45),
                blurRadius: 22,
                spreadRadius: -3),
          ],
        ),
        child: const Icon(Icons.auto_awesome, color: Colors.white, size: 26),
      );
}
