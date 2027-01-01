import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The address a code was mailed to that is not typed yet. Android may close
/// the app while the mail is read, and the page for the code is gone with it:
/// the first page then offers to go on. Never the password.
abstract final class WaitingCode {
  static const _key = 'waiting_code';

  /// The server takes no code that is older.
  static const _life = Duration(hours: 24);

  static Future<void> keep(String address) async {
    if (kIsWeb) return; // the browser may be somebody else's
    try {
      await (await SharedPreferences.getInstance()).setStringList(
          _key, [address, '${DateTime.now().millisecondsSinceEpoch}']);
    } catch (_) {
      debugPrint('The address of a code could not be kept');
    }
  }

  static Future<String?> address() async {
    try {
      final kept = (await SharedPreferences.getInstance()).getStringList(_key);
      if (kept == null) return null;
      final since = DateTime.fromMillisecondsSinceEpoch(int.parse(kept[1]));
      if (DateTime.now().difference(since) < _life) return kept[0];
      await forget();
    } catch (_) {
      // Without it the page is as it always was.
    }
    return null;
  }

  static Future<void> forget() async {
    try {
      await (await SharedPreferences.getInstance()).remove(_key);
    } catch (_) {
      debugPrint('The address of a code could not be forgotten');
    }
  }
}
