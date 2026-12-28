import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/services/supabase_service.dart';

/// The second step of a sign-in: the code of an authenticator app, for whoever
/// has switched it on. The server asks for it as well: without it there are no
/// admin rights (202612280101_admin_second_step.sql).
class SecondStep {
  const SecondStep();
  GoTrueClient get _auth => SupabaseService.client.auth;

  /// Whether [session] still waits for its code. The server ends such a
  /// sign-in after 15 minutes.
  static bool waitsFor(Session? session) =>
      session != null &&
      phonesOf(session.user).isNotEmpty &&
      _level(session.accessToken) != 'aal2';

  /// The authenticators of [user] that are in use.
  static List<Factor> phonesOf(User? user) => [
        for (final factor in user?.factors ?? const <Factor>[])
          if (factor.factorType == FactorType.totp &&
              factor.status == FactorStatus.verified)
            factor
      ];

  static Object? _level(String token) {
    try {
      return (jsonDecode(utf8.decode(
              base64Url.decode(base64Url.normalize(token.split('.')[1]))))
          as Map)['aal'];
    } catch (_) {
      return null;
    }
  }

  /// Whether I have switched it on.
  bool get on => phonesOf(_auth.currentUser).isNotEmpty;

  Future<List<Factor>> phones() async => (await _auth.mfa.listFactors()).totp;

  /// A new authenticator: its secret, and the id to [confirm] it with. One
  /// that was begun before and never confirmed goes.
  Future<({String id, String secret, String uri, String qr})> begin() async {
    for (final factor in (await _auth.mfa.listFactors()).all) {
      if (factor.status != FactorStatus.verified) {
        await _auth.mfa.unenroll(factor.id);
      }
    }
    final now = DateTime.now().toIso8601String();
    final made = await _auth.mfa
        .enroll(issuer: 'Night Owl UB', friendlyName: now.substring(0, 19));
    final totp = made.totp!;
    return (
      id: made.id,
      secret: totp.secret,
      uri: totp.uri,
      // An SVG behind "data:image/svg+xml;utf-8,".
      qr: totp.qrCode.substring(totp.qrCode.indexOf(',') + 1)
    );
  }

  Future<void> confirm(String id, String code) =>
      _auth.mfa.challengeAndVerify(factorId: id, code: code);

  /// Passes the second step with a code of any of the authenticators.
  Future<void> pass(String code) async {
    final phones = phonesOf(_auth.currentUser);
    for (final (i, phone) in phones.indexed) {
      try {
        return await confirm(phone.id, code);
      } on AuthException catch (error) {
        if (error.code != _wrong || i == phones.length - 1) rethrow;
      }
    }
  }

  Future<void> remove(String id) async {
    await _auth.mfa.unenroll(id);
    await _auth.refreshSession();
  }

  static const _wrong = 'mfa_verification_failed';

  static String say(Object error) => switch (error) {
        AuthException(code: _wrong || 'mfa_challenge_expired') => tr(
            'Код буруу эсвэл хугацаа нь дууссан байна. Апп дээрх шинэ кодыг бичээрэй.'),
        AuthException(statusCode: '429') =>
          tr('Хэт олон оролдлого. Түр хүлээгээд дахин оролдоно уу.'),
        _ =>
          tr('Баталгаажуулж чадсангүй. Сүлжээгээ шалгаад дахин оролдоно уу.'),
      };
}

final secondStepProvider = Provider<SecondStep>((_) => const SecondStep());
