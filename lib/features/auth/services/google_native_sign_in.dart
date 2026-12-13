import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum GoogleNativeStatus { signedIn, cancelled, unavailable }

/// What the phone's own Google account sheet answered.
class GoogleNativeResult {
  final GoogleNativeStatus status;

  /// The chosen account's Google ID token, when [status] is signedIn.
  final String? idToken;

  /// Why the sheet could not be used, when [status] is unavailable.
  final String? reason;

  const GoogleNativeResult.signedIn(String this.idToken)
      : status = GoogleNativeStatus.signedIn,
        reason = null;
  const GoogleNativeResult.cancelled()
      : status = GoogleNativeStatus.cancelled,
        idToken = null,
        reason = null;
  const GoogleNativeResult.unavailable(String this.reason)
      : status = GoogleNativeStatus.unavailable,
        idToken = null;
}

/// Sign in with Google inside the app on Android: the phone's Google accounts
/// appear in a sheet over the app instead of a browser page
/// (android/.../GoogleSignInChannel.kt, Credential Manager).
///
/// Elsewhere, and whenever Google cannot answer (for example before the
/// Android OAuth client is registered), the result is unavailable and the
/// caller uses the browser sign-in instead.
class GoogleNativeSignIn {
  static const channel = MethodChannel('night_owl/google_sign_in');

  final bool Function() _isAndroid;

  GoogleNativeSignIn({bool Function()? isAndroid})
      : _isAndroid = isAndroid ??
            (() => !kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  bool get available => _isAndroid();

  /// [nonce] is the SHA-256 of the raw nonce later given to Supabase.
  Future<GoogleNativeResult> signIn(
      {required String serverClientId, required String nonce}) async {
    if (!available) return const GoogleNativeResult.unavailable('platform');
    if (serverClientId.trim().isEmpty) {
      return const GoogleNativeResult.unavailable('no_client_id');
    }
    try {
      final answer = await channel.invokeMapMethod<String, Object?>(
          'signIn', {'serverClientId': serverClientId, 'nonce': nonce});
      final token = answer?['idToken'];
      switch (answer?['status']) {
        case 'ok' when token is String && token.isNotEmpty:
          return GoogleNativeResult.signedIn(token);
        case 'cancelled':
          return const GoogleNativeResult.cancelled();
      }
      return GoogleNativeResult.unavailable(
          answer?['reason']?.toString() ?? 'no_answer');
    } on PlatformException catch (error) {
      return GoogleNativeResult.unavailable(error.code);
    } on MissingPluginException {
      return const GoogleNativeResult.unavailable('no_channel');
    }
  }
}
