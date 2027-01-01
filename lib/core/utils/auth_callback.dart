import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/tr.dart';

/// Preserve web deployment paths while stripping OAuth codes/tokens from the
/// return URL. Native callbacks match the platform URL scheme registration.
String oauthRedirectUrl({required bool isWeb, required Uri baseUri}) {
  if (!isWeb) return 'com.nightowl.ub://login-callback/';
  return Uri(
          scheme: baseUri.scheme,
          host: baseUri.host,
          port: baseUri.hasPort ? baseUri.port : null,
          path: baseUri.path.isEmpty ? '/' : baseUri.path)
      .toString();
}

bool hasOAuthCallback(Uri uri) =>
    uri.queryParameters.containsKey('code') ||
    uri.queryParameters.containsKey('error') ||
    uri.fragment.contains('access_token=') ||
    uri.fragment.contains('error_description=');

/// Browser history should not retain consumed login credentials after reload.
Uri cleanAuthCallbackUrl(Uri uri) {
  const authKeys = {
    'code',
    'state',
    'error',
    'error_code',
    'error_description',
    'access_token',
    'refresh_token',
    'provider_token',
    'provider_refresh_token',
    'expires_in',
    'expires_at',
    'token_type',
    'token_hash',
    'type'
  };
  final keep = Map<String, List<String>>.from(uri.queryParametersAll)
    ..removeWhere((key, _) => authKeys.contains(key));
  return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
      queryParameters: keep.isEmpty ? null : keep,
      fragment: '/auth');
}

/// The error code to show for a failed sign-in callback. A missing PKCE
/// verifier (link opened on another device, or after another sign-in try)
/// has no server code, so it is named here.
String? authCallbackCode(Object error) {
  if (error is! AuthException) return null;
  if (error.message.contains('Code verifier')) return 'bad_code_verifier';
  // An old or used e-mail link: "access_denied", with the reason beside it.
  if (error.statusCode == 'otp_expired') return 'otp_expired';
  return error.code;
}

String oauthCallbackErrorMessage(String? code) => switch (code) {
      // Opened on another phone, too late or twice. It can be the mail of a
      // sign-up (the address counts as confirmed) or of a forgotten password.
      'bad_code_verifier' ||
      'flow_state_not_found' ||
      'flow_state_expired' ||
      'otp_expired' =>
        tr('Холбоосоор нэвтэрч чадсангүй. Имэйл, нууц үгээрээ нэвтэрнэ үү. '
            'Нууц үгээ мартсан бол шинэ холбоос аваад, энэ утсан дээрээ нээгээрэй.'),
      'access_denied' =>
        tr('Нэвтрэлт цуцлагдлаа. Дахин оролдох эсвэл өөр аргаар нэвтэрнэ үү.'),
      'provider_disabled' =>
        tr('Энэ нэвтрэх арга одоогоор идэвхгүй байна. Өөр аргаар нэвтэрнэ үү.'),
      // No link at all: the server ended the session meanwhile (the password
      // was changed elsewhere, the account deleted on another phone).
      'refresh_token_not_found' ||
      'refresh_token_already_used' ||
      'session_not_found' ||
      'session_expired' =>
        tr('Нэвтрэх эрх дууссан байна. Дахин нэвтэрнэ үү.'),
      _ =>
        tr('Нэвтрэх холбоос хүчингүй эсвэл хугацаа нь дууссан байна. Дахин нэвтэрнэ үү.'),
    };
