import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/widgets/gradient_button.dart';
import '../services/second_step.dart';
import '../widgets/auth_ui.dart';
import '../widgets/code_field.dart';
import '../widgets/password_form.dart';

/// After the password: the code of the authenticator app. The router shows it
/// instead of every other page until the sign-in has passed, and leads on by
/// itself.
class SecondStepScreen extends ConsumerStatefulWidget {
  const SecondStepScreen({super.key});
  @override
  ConsumerState<SecondStepScreen> createState() => _SecondStepScreenState();
}

class _SecondStepScreenState extends ConsumerState<SecondStepScreen> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _pass() async {
    if (_busy) return;
    if (_code.text.length < 6) {
      setState(() => _error = tr('6 оронтой кодоо бүтнээр нь бичнэ үү.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(secondStepProvider)
          .pass(_code.text)
          .timeout(const Duration(seconds: 20));
    } catch (error) {
      if (!mounted) return;
      _code.clear();
      setState(() => _error = SecondStep.say(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Back to the sign-in: another account, or no phone at hand.
  Future<void> _leave() async {
    setState(() => _busy = true);
    try {
      await Supabase.instance.client.auth.signOut(scope: SignOutScope.local);
    } catch (_) {
      // The sign-in of this phone is gone already; the server ends its side
      // after 15 minutes.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        child: AuthFormScaffold(
          title: tr('2 дахь шат'),
          description: tr(
              'Authenticator апп дээрх Night Owl-ийн 6 оронтой кодыг бичнэ үү. Код 30 секунд тутам солигдоно.'),
          icon: Icons.verified_user_outlined,
          onBack: _busy ? null : _leave,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CodeField(
                  key: const ValueKey('second-step-code'),
                  controller: _code,
                  label: tr('6 оронтой код'),
                  enabled: !_busy,
                  onDone: _pass),
              if (_error != null) ...[
                const SizedBox(height: 16),
                Semantics(liveRegion: true, child: AuthErrorBox(_error!)),
              ],
              const SizedBox(height: 24),
              GradientButton(
                  key: const ValueKey('second-step-pass'),
                  label: tr('Баталгаажуулах'),
                  busy: _busy,
                  onPressed: _pass),
              const SizedBox(height: 8),
              TextButton(
                  key: const ValueKey('second-step-leave'),
                  onPressed: _busy ? null : _leave,
                  child: Text(tr('Гарах, өөр бүртгэлээр нэвтрэх'))),
            ],
          ),
        ),
      );
}
