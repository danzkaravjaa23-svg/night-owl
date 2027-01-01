import 'package:shared_preferences/shared_preferences.dart';

import 'temporary_files_stub.dart'
    if (dart.library.io) 'temporary_files_io.dart';

/// What an account leaves on this phone besides its session: the pictures and
/// videos it saw, the copies of what it picked, and the files of its chats.
/// Once it is [deleted], also everything that is kept here under its number.
///
/// Never throws. Story drafts lie elsewhere and stay: whoever signs out may
/// come back to them.
Future<void> forgetAccount({String? deleted}) async {
  if (deleted != null) {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys()) {
        if (key.contains(deleted) || prefs.get(key) == deleted) {
          await prefs.remove(key);
        }
      }
    } catch (_) {
      // What is left opens nothing without the account.
    }
  }
  await emptyTemporaryFiles();
}
