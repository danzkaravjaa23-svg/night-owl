import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// How this phone last signed in ('google', 'apple' or 'email'), so that the
/// sign-in pages can say so. The server's own times are not kept up to date.
abstract final class LastSignIn {
  static const _last = 'last_sign_in', _tried = 'last_sign_in_tried';

  static Future<String?> read() async {
    try {
      return (await SharedPreferences.getInstance()).getString(_last);
    } catch (_) {
      return null;
    }
  }

  /// Before signing in. It counts only once a session came: Google may answer
  /// much later, through a link into the app, or never.
  static Future<void> trying(String method) async {
    try {
      await (await SharedPreferences.getInstance()).setString(_tried, method);
    } catch (_) {
      debugPrint('Sign-in method could not be kept');
    }
  }

  static Future<void> remember(AuthState state) async {
    final user = state.session?.user;
    if (user == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final tried = state.event == AuthChangeEvent.signedIn
          ? prefs.getString(_tried)
          : null;
      if (tried != null) {
        await prefs.setString(_last, tried);
        await prefs.remove(_tried);
      } else if (!prefs.containsKey(_last)) {
        // Signed in before the app kept this: sure only with a single way in.
        final ways = user.appMetadata['providers'];
        if (ways is List && ways.length == 1) {
          await prefs.setString(_last, '${ways.single}');
        }
      }
    } catch (_) {
      debugPrint('Sign-in method could not be kept');
    }
  }
}
