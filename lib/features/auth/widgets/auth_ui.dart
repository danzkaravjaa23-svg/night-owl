import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/auth_callback.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/night_owl_brand.dart';
import '../../../core/widgets/owl_loading.dart';
import '../services/account_credentials_service.dart';
import '../services/apple_auth_service.dart';
import '../services/auth_provider_settings.dart';
import '../services/google_native_sign_in.dart';
import '../services/last_sign_in.dart';
import '../../../core/l10n/tr.dart';

/// Нэвтрэлтийн дэлгэцүүдийн хуваалцсан UI хэсгүүд.
/// login/register/forgot дээр давхардаж байсан кодыг нэг дор нэгтгэв.

// ── Нууц үгийн доод урт — бүх auth дэлгэцэд нэг стандарт ──
const int kPasswordMinLength = 8;

// ── Google нэвтрэлт ──
// Android: апп дотроо утасны Google данснуудын жагсаалт гарна (browser
// нээгдэхгүй). Бусад үед, эсвэл Google хариулж чадахгүй бол OAuth (web:
// одоогийн origin, native: deep link руу буцна).
Future<void> signInWithGoogle(
    {AuthProviderSettings? settings, GoogleNativeSignIn? native}) async {
  await (settings ?? AuthProviderSettings.shared).requireGoogle();
  await LastSignIn.trying('google');
  final auth = Supabase.instance.client.auth;
  final google = native ?? GoogleNativeSignIn();
  if (google.available) {
    final rawNonce = auth.generateRawNonce();
    final result = await google.signIn(
      serverClientId: AppConstants.googleWebClientId,
      nonce: sha256.convert(utf8.encode(rawNonce)).toString(),
    );
    switch (result.status) {
      case GoogleNativeStatus.cancelled:
        return;
      case GoogleNativeStatus.signedIn:
        final response = await auth.signInWithIdToken(
          provider: OAuthProvider.google,
          idToken: result.idToken!,
          nonce: rawNonce,
        );
        if (response.session == null) {
          throw StateError('Google sign-in was not confirmed');
        }
        return;
      case GoogleNativeStatus.unavailable:
        debugPrint('In-app Google sign-in unavailable (${result.reason}); '
            'using the browser');
    }
  }
  final opened = await auth.signInWithOAuth(
    OAuthProvider.google,
    // AndroidManifest-ийн intent-filter-тэй тохирно; Supabase Redirect URLs-д бүртгэнэ
    redirectTo: oauthRedirectUrl(isWeb: kIsWeb, baseUri: Uri.base),
  );
  if (!opened) throw StateError('Unable to open Google sign-in');
}

/// Between signing in and signing up: Back from either leads to the page both
/// were opened from.
void swapAuthPage(BuildContext context, String route) => context.canPop()
    ? context.pushReplacement(route)
    : context.go(route);

/// The iPhone shows Google's page as a sheet of the app and leaves it there
/// when the answer has come. Does nothing when there is no sheet.
Future<void> closeSignInSheet() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
  try {
    await closeInAppWebView();
  } catch (_) {
    // The person can still close it by hand.
  }
}

/// Signs up with e-mail. For an address that is not confirmed yet the server
/// only sends its mail again, so this is also "send it again".
Future<AuthResponse> signUpWithEmail(String email, String password,
    {Map<String, dynamic>? data}) async {
  await LastSignIn.trying('email');
  return Supabase.instance.client.auth.signUp(
    email: email.trim(),
    password: password,
    // The mail holds a code (EmailCodeScreen). Its link, for the builds before
    // that page, opens the app, which finishes sign-in.
    emailRedirectTo: oauthRedirectUrl(isWeb: kIsWeb, baseUri: Uri.base),
    data: data,
    // Back waits for the answer, so it may not take for ever.
  ).timeout(const Duration(seconds: 20));
}

/// Confirms a new account with the code of its mail, which signs in as well.
Future<void> confirmEmail(String email, String code, String password) async {
  final confirmed = await Supabase.instance.client.auth
      .verifyOTP(email: email.trim(), token: code, type: OtpType.signup);
  // Who signs up twice keeps the first password on the server, even when it
  // was somebody else who chose it. The mail proves whose address it is.
  try {
    await AccountCredentialsService()
        .updatePassword(password, ownerId: confirmed.user!.id);
  } on AccountCredentialsFailure {
    // Nearly always "same password": there is nothing to change.
  }
}

/// Талбарт бичигдэх текстийн нэгдсэн хэв маяг — бүх auth талбар үүнийг
/// хэрэглэнэ (өмнө нь талбар бүр түүхий TextStyle дамжуулж, төрлийн
/// шатлалаас гардаг байсан).
TextStyle get authFieldStyle =>
    AppTextStyles.bodyLg.copyWith(color: AppColors.textPrimary);

// ── Талбарын нийтлэг чимэглэл — намуун дүүргэлт, хүрээ зөвхөн фокус ба
// алдаанд гарна ──
InputDecoration authInputDec({
  required String hint, required IconData icon, Widget? suffix,
}) {
  OutlineInputBorder b(Color c, [double w = 1]) => OutlineInputBorder(
    borderRadius: AppRadii.mdR,
    borderSide: BorderSide(color: c, width: w));
  return InputDecoration(
    hintText: hint,
    // Hint нь бичсэн текстийн хэмжээтэй ижил — зөвхөн өнгөөр ялгарна
    hintStyle: AppTextStyles.bodyLg.copyWith(color: AppColors.textSecondary),
    prefixIcon: Icon(icon, color: AppColors.textTertiary, size: 20),
    suffixIcon: suffix,
    filled: true,
    fillColor: AppColors.bgSurface,
    enabledBorder: b(Colors.transparent),
    focusedBorder: b(AppColors.neonCyan.withValues(alpha: 0.75), 1.2),
    // Алдааны хүрээ — горимын danger (Day-д #C81E3A, DS-01)
    errorBorder: b(AppColors.danger.withValues(alpha: 0.55)),
    focusedErrorBorder: b(AppColors.danger.withValues(alpha: 0.8), 1.2),
  );
}

/// Орох анимаци — fade + 12px дээш гулсалт, index бүрт 40ms шатлана.
class AuthEntrance extends StatelessWidget {
  final int index;
  final Widget child;
  const AuthEntrance({super.key, this.index = 0, required this.child});
  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduced(context)) return child;
    final delay = index * 40;
    final total = 220 + delay;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: total),
      curve: Interval(delay / total, 1, curve: Curves.easeOut),
      builder: (_, t, c) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, 12 * (1 - t)), child: c),
      ),
      child: child,
    );
  }
}

/// How high the page is for its form, as if the text had its usual size: the
/// keyboard takes from it, and so does large text. Ask with the context of the
/// page: inside its Scaffold the keyboard is taken off already.
double authRoom(BuildContext context) =>
    (MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom) /
    MediaQuery.textScalerOf(context).scale(1);

/// With less room than this (authRoom) the words over a form go.
const double kGreetingRoom = 520;

/// What stands over a form and may become lower: the form moves along with it
/// and does not jump.
class AuthHead extends StatelessWidget {
  final Alignment alignment;
  final Widget child;
  const AuthHead(
      {super.key,
      this.alignment = Alignment.bottomCenter,
      required this.child});

  @override
  Widget build(BuildContext context) => AppMotion.reduced(context)
      ? child
      : AnimatedSize(
          duration: AppMotion.exit,
          curve: Curves.easeOutCubic,
          alignment: alignment,
          child: child);
}

/// The owl and the words over the form of signing in and of signing up. The
/// form comes first: with little [room] (authRoom) the owl goes, then all.
class AuthGreeting extends StatelessWidget {
  final double room;
  final String title, words;
  const AuthGreeting(
      {super.key,
      required this.room,
      required this.title,
      required this.words});

  @override
  Widget build(BuildContext context) => AuthHead(
      child: room < kGreetingRoom
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: AppSpacing.pageH,
              child: Column(children: [
                // A phone of 740 whose buttons are not part of the page has 692.
                if (room >= 680) ...[
                  const NightOwlMark(size: 56),
                  const SizedBox(height: 12),
                ],
                Text(title,
                    textAlign: TextAlign.center, style: AppTextStyles.h1),
                const SizedBox(height: 6),
                Text(words,
                    textAlign: TextAlign.center,
                    style: AppTextStyles.bodyMd
                        .copyWith(color: AppColors.textSecondary)),
              ])));
}

// Нэвтрэлтийн хүсэлт үргэлжилж байх үеийн брэндийн тэмдэг.
class BtnSpinner extends StatelessWidget {
  const BtnSpinner({super.key});
  @override
  Widget build(BuildContext context) =>
      OwlLoading(size: 20, compact: true, message: tr('Түр хүлээнэ үү'));
}

/// Дарахад агшиж (0.96), hover дээр заагч гардаг tap wrapper — web мэдрэмж.
class TapScale extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  const TapScale({super.key, required this.child, this.onTap});
  @override
  State<TapScale> createState() => _TapScaleState();
}

class _TapScaleState extends State<TapScale> {
  bool _down = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: widget.onTap != null
        ? SystemMouseCursors.click : MouseCursor.defer,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) => setState(() => _down = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _down && !AppMotion.reduced(context) ? 0.96 : 1.0,
        duration: AppMotion.duration(context, AppMotion.press),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    ),
  );
}

class FieldLabel extends StatelessWidget {
  final String label;
  const FieldLabel(this.label, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 2),
    // Формын шошго — өгүүлбэрийн бичиглэл, уншигдахуйц контраст
    child: Text(label, style: AppTextStyles.labelSm.copyWith(
      color: AppColors.textSecondary, letterSpacing: 0.4)),
  );
}

/// Auth дэлгэцүүдийн буцах товч — апп даяарх [GlassIconButton] (DS-06):
/// 40px шилэн диск, 44px хүрэх талбар, [AppIcons.back], "Буцах" tooltip нь
/// дэлгэц уншигчийн шошго болно.
class GlassBack extends StatelessWidget {
  final VoidCallback onTap;
  const GlassBack({super.key, required this.onTap});
  @override
  Widget build(BuildContext context) => GlassIconButton(
    icon: AppIcons.back,
    iconSize: 24,
    tooltip: tr('Буцах'),
    onTap: onTap,
  );
}

class AuthGlyph extends StatelessWidget {
  final IconData icon;
  const AuthGlyph({super.key, required this.icon});
  @override
  Widget build(BuildContext context) => Container(
    width: 56, height: 56,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(AppRadii.lg),
      boxShadow: [
        BoxShadow(color: AppColors.neonCyan.withValues(alpha: 0.20),
          blurRadius: 22, spreadRadius: -4),
      ],
    ),
    // Шилэн medallion — blur-гүй glass (web perf)
    child: Container(
      decoration: BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: BorderRadius.circular(AppRadii.lg),
      ),
      child: Icon(icon, color: AppColors.neonCyan, size: 26),
    ),
  );
}

class OrDivider extends StatelessWidget {
  /// Үргэлж харанхуй дэлгэц (нүүр хуудас) дээр.
  final bool onDark;
  const OrDivider({super.key, this.onDark = false});
  @override
  Widget build(BuildContext context) {
    final line = onDark ? AppColors.hairlineDark : AppColors.hairline;
    final label = AppTextStyles.caption;
    return Row(children: [
      Expanded(child: Divider(color: line)),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Text(tr('эсвэл'), style: onDark ? label.onDark : label),
      ),
      Expanded(child: Divider(color: line)),
    ]);
  }
}

class GoogleMark extends StatelessWidget {
  const GoogleMark({super.key});

  static const String _svg =
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48"><path fill="#FFC107" d="M43.611 20.083H42V20H24v8h11.303c-1.649 4.657-6.08 8-11.303 8-6.627 0-12-5.373-12-12s5.373-12 12-12c3.059 0 5.842 1.154 7.961 3.039l5.657-5.657C34.046 6.053 29.268 4 24 4 12.955 4 4 12.955 4 24s8.955 20 20 20 20-8.955 20-20c0-1.341-.138-2.65-.389-3.917z"/><path fill="#FF3D00" d="M6.306 14.691l6.571 4.819C14.655 15.108 18.961 12 24 12c3.059 0 5.842 1.154 7.961 3.039l5.657-5.657C34.046 6.053 29.268 4 24 4 16.318 4 9.656 8.337 6.306 14.691z"/><path fill="#4CAF50" d="M24 44c5.166 0 9.86-1.977 13.409-5.192l-6.19-5.238C29.211 35.091 26.715 36 24 36c-5.202 0-9.619-3.317-11.283-7.946l-6.522 5.025C9.505 39.556 16.227 44 24 44z"/><path fill="#1976D2" d="M43.611 20.083H42V20H24v8h11.303c-.792 2.237-2.231 4.166-4.087 5.571.001-.001.002-.001.003-.002l6.19 5.238C36.971 39.205 44 34 44 24c0-1.341-.138-2.65-.389-3.917z"/></svg>';

  @override
  Widget build(BuildContext context) => SvgPicture.string(
    _svg, width: 20, height: 20,
  );
}

class AuthErrorBox extends StatelessWidget {
  final String message;
  const AuthErrorBox(this.message, {super.key});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    // Горимын danger (Night #FF4566, Day #C81E3A) — Day-д хуучин улаан
    // 2.9:1 байсан тул текст уншигдахгүй байв (DS-01)
    decoration: BoxDecoration(
      color: AppColors.danger.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(AppRadii.md),
      border: Border.all(color: AppColors.danger.withValues(alpha: 0.35)),
      // Зөөлөн улаан glow — анхааруулга мэдрэгдэхүйц ч түрэмгий биш
      boxShadow: [BoxShadow(color: AppColors.danger.withValues(alpha: 0.14),
        blurRadius: 18, spreadRadius: -6)],
    ),
    child: Row(children: [
      Icon(Icons.error_outline, color: AppColors.danger, size: 16),
      const SizedBox(width: 8),
      Expanded(child: Text(message,
        style: AppTextStyles.bodySm.copyWith(
          color: AppColors.danger, height: 1.35))),
    ]),
  );
}

class AuthAura extends StatelessWidget {
  const AuthAura({super.key});
  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: IgnorePointer(
      child: Stack(children: [
        Positioned(
          top: -130, right: -110,
          child: _blob(280, AppColors.accentPurple.withValues(alpha: 0.34)),
        ),
        Positioned(
          top: 40, left: -120,
          child: _blob(260, AppColors.neonCyanDark.withValues(alpha: 0.16)),
        ),
        Positioned(
          bottom: -120, left: 20,
          child: _blob(300, AppColors.accentStart.withValues(alpha: 0.16)),
        ),
      ]),
    ),
  );

  Widget _blob(double size, Color color) => Container(
    width: size, height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: RadialGradient(colors: [color, color.withValues(alpha: 0)]),
    ),
  );
}

/// Native iOS uses Apple credentials; other platforms use verified OAuth.
/// Provider signing keys are configured server-side, never in the app.
class AppleSignInButton extends StatefulWidget {
  /// Web болон Android дээр Apple нэвтрэлт Supabase OAuth-оор явдаг бөгөөд
  /// серверийн Apple provider асаалттай үед л ажиллана. Одоо provider
  /// унтраалттай (docs/APPLE_SIGN_IN_SETUP.md) тул тэнд товч зөвхөн алдаа
  /// өгдөг байсан — иймээс нуусан. Provider-ийг асаах release-д үүнийг
  /// true болгоно: эс бөгөөс iPhone дээр Apple-ээр бүртгүүлсэн хэрэглэгч
  /// web, Android дээр нэвтэрч чадахгүй.
  static const bool oauthOffIosEnabled = false;

  /// Apple товч харагдах эсэх. Native iOS апп-д үргэлж (App Store 4.8);
  /// бусад платформд [oauthOffIosEnabled] үед л. Дуудах газар бүр энэ
  /// шалгуураар товч болон зөвхөн түүнд хамаарах зайг огт байрлуулахгүй.
  static bool get isAvailable =>
      oauthOffIosEnabled ||
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

  final Future<void> Function()? onSignIn;
  final bool onDark;
  final bool enabled;
  final ValueChanged<bool>? onBusyChanged;
  /// Булангийн радиус. Анхдагч нь pill — Google товч болон апп-ын бүх товч
  /// pill хэлбэртэй (DS-03).
  final double borderRadius;
  const AppleSignInButton({super.key, this.onSignIn, this.onDark = false,
    this.enabled = true, this.onBusyChanged,
    this.borderRadius = AppRadii.pill});
  @override
  State<AppleSignInButton> createState() => _AppleSignInButtonState();
}

class _AppleSignInButtonState extends State<AppleSignInButton> {
  bool _busy = false;
  Future<void> _signIn() async {
    if (_busy || !widget.enabled) return;
    setState(() => _busy = true);
    widget.onBusyChanged?.call(true);
    try {
      await (widget.onSignIn ?? signInWithApple)();
    } catch (error) {
      if (mounted) {
        final message = error is AppleSignInFailure ? error.message
          : tr('Apple-ээр нэвтрэхэд алдаа гарлаа. Дахин оролдоно уу.');
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        widget.onBusyChanged?.call(false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(padding: const EdgeInsets.only(top: 12), child: OutlinedButton.icon(
      onPressed: _busy || !widget.enabled ? null : _signIn,
      style: OutlinedButton.styleFrom(
        foregroundColor: widget.onDark ? Colors.white : AppColors.textPrimary,
        minimumSize: const Size.fromHeight(52),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(widget.borderRadius))),
      icon: const Icon(Icons.apple),
      label: Text(_busy ? tr('Түр хүлээнэ үү…') : tr('Apple-ээр үргэлжлүүлэх'))));
  }
}
