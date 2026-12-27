import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/gradient_button.dart';
import '../widgets/auth_ui.dart';
import '../widgets/password_form.dart';

/// A new person types the code of the confirmation mail here. It signs them
/// in, and the router leads on to the intro. Opened from signing up, and from
/// signing in to an account that was never confirmed.
class EmailCodeScreen extends StatefulWidget {
  final String email, password;
  const EmailCodeScreen(
      {super.key, required this.email, required this.password});

  static void open(BuildContext context,
          {required String email, required String password}) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => EmailCodeScreen(email: email, password: password)));

  @override
  State<EmailCodeScreen> createState() => _EmailCodeScreenState();
}

class _EmailCodeScreenState extends State<EmailCodeScreen> {
  final _code = TextEditingController();
  bool _checking = false, _sending = false;
  String? _error;
  bool get _busy => _checking || _sending;

  /// Back waits for an answer, so an answer may not take for ever.
  static const _patience = Duration(seconds: 20);

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    if (_busy) return;
    // How long a code is, is a setting of the server: six digits or more.
    if (_code.text.length < 6) {
      setState(() => _error = tr('Захидалд ирсэн кодыг бүтнээр нь бичнэ үү.'));
      return;
    }
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      await confirmEmail(widget.email, _code.text, widget.password)
          .timeout(_patience);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = switch (error) {
            AuthException(statusCode: '429') =>
              tr('Хэт олон оролдлого. Түр хүлээгээд дахин оролдоно уу.'),
            // The server does not say which of the two it is.
            AuthException(code: 'otp_expired') => tr(
                'Код буруу эсвэл хугацаа нь дууссан байна. Шалгаад дахин бичих эсвэл шинэ код аваарай.'),
            _ => tr('Баталгаажуулж чадсангүй. Сүлжээгээ шалгаад дахин оролдоно уу.'),
          });
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _sendAgain() async {
    if (_busy) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    var said = tr('Шинэ код илгээлээ. Өмнөх код хүчингүй боллоо.');
    try {
      final answer = await signUpWithEmail(widget.email, widget.password)
          .timeout(_patience);
      if (!mounted) return;
      _code.clear();
      if (answer.user?.identities?.isEmpty ?? false) {
        // Confirmed meanwhile, by the link of the mail or by a code whose
        // answer got lost: the server sends nothing (as in RegisterScreen).
        setState(() {
          _sending = false;
          _error = tr(
              'Энэ имэйл бүртгэлтэй байж магадгүй. Нэвтрэх эсвэл нууц үгээ сэргээнэ үү.');
        });
        return;
      }
    } catch (_) {
      // Mostly too early: the server sends one mail a minute.
      said = tr('Илгээж чадсангүй. Минутын дараа дахин оролдоно уу.');
    }
    if (!mounted) return;
    setState(() => _sending = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(said)));
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_busy,
        child: AuthFormScaffold(
          title: tr('Имэйлээ баталгаажуулах'),
          description: tr(
              '{0} хаяг руу илгээсэн кодыг бичнэ үү. Захидал харагдахгүй бол спам хавтсаа шалгаарай.',
              [widget.email]),
          icon: Icons.mark_email_read_outlined,
          // Back leads to the form, where a wrong address can be put right.
          onBack: _busy ? null : () => Navigator.of(context).pop(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                label: tr('Баталгаажуулах код'),
                child: TextField(
                  key: const ValueKey('email-code'),
                  controller: _code,
                  autofocus: true,
                  enabled: !_busy,
                  keyboardType: TextInputType.number,
                  autofillHints: const [AutofillHints.oneTimeCode],
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(10),
                  ],
                  textAlign: TextAlign.center,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _confirm(),
                  style: AppTextStyles.displayMd.copyWith(letterSpacing: 6),
                  decoration: InputDecoration(
                      hintText: '000000',
                      hintStyle: AppTextStyles.displayMd.copyWith(
                          letterSpacing: 6, color: AppColors.textTertiary)),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 16),
                Semantics(liveRegion: true, child: AuthErrorBox(_error!)),
              ],
              const SizedBox(height: 24),
              GradientButton(
                key: const ValueKey('email-code-confirm'),
                label: tr('Баталгаажуулах'),
                busy: _checking,
                onPressed: _sending ? null : _confirm,
              ),
              const SizedBox(height: 8),
              TextButton(
                key: const ValueKey('email-code-again'),
                onPressed: _busy ? null : _sendAgain,
                child:
                    Text(_sending ? tr('Илгээж байна…') : tr('Код дахин авах')),
              ),
            ],
          ),
        ),
      );
}
