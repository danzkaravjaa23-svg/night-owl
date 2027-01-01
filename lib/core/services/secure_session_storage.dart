import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Keeps the login session in the iOS Keychain (Android: encrypted with a key
/// of the key store) instead of plain preferences (which are readable in
/// unencrypted device backups).
///
/// A session saved by an older build in SharedPreferences is moved over on
/// first use, so updating the app does not sign anyone out. If the Keychain
/// is unavailable the old storage keeps working until the next start.
class SecureSessionStorage extends LocalStorage {
  final String persistSessionKey;
  final FlutterSecureStorage _secure;
  SecureSessionStorage(
      {required this.persistSessionKey, FlutterSecureStorage? secure})
      : _secure = secure ??
            const FlutterSecureStorage(
                iOptions: IOSOptions(
                    accessibility: KeychainAccessibility.first_unlock));

  bool _fallback = false;

  @override
  Future<void> initialize() async {
    for (var tries = 1;; tries++) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final plain = prefs.getString(persistSessionKey);
        if (plain != null) {
          // Always the newer one: it is only written here while the Keychain
          // does not answer. What the Keychain still has may be of the
          // account before.
          await _secure.write(key: persistSessionKey, value: plain);
          await prefs.remove(persistSessionKey);
        } else {
          await _secure.read(key: persistSessionKey); // probe availability
        }
        return;
      } catch (_) {
        // Android's key store can fail for a moment: no reason to sign
        // somebody out.
        if (tries == 3) {
          _fallback = true;
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
  }

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  @override
  Future<bool> hasAccessToken() async => (await accessToken()) != null;

  @override
  Future<String?> accessToken() async {
    if (_fallback) return (await _prefs).getString(persistSessionKey);
    try {
      return await _secure.read(key: persistSessionKey);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> removePersistedSession() async {
    try {
      await _secure.delete(key: persistSessionKey);
    } catch (_) {}
    await (await _prefs).remove(persistSessionKey);
  }

  @override
  Future<void> persistSession(String persistSessionString) async {
    if (!_fallback) {
      try {
        await _secure.write(
            key: persistSessionKey, value: persistSessionString);
        return;
      } catch (_) {
        _fallback = true;
      }
    }
    await (await _prefs).setString(persistSessionKey, persistSessionString);
  }
}
