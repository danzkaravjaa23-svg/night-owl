import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/services/secure_session_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _key = 'sb-test-auth-token';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a session saved by an older build moves to the Keychain once',
      () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({_key: 'legacy-session'});
    final storage = SecureSessionStorage(persistSessionKey: _key);
    await storage.initialize();
    expect(await storage.accessToken(), 'legacy-session',
        reason: 'updating the app must not sign the user out');
    expect((await SharedPreferences.getInstance()).getString(_key), isNull,
        reason: 'the plain copy is removed');
    expect(
        await const FlutterSecureStorage().read(key: _key), 'legacy-session');
  });

  test('a session saved while the Keychain was away is the newer one',
      () async {
    FlutterSecureStorage.setMockInitialValues({_key: 'the-account-before'});
    SharedPreferences.setMockInitialValues({_key: 'signed-in-since'});
    final storage = SecureSessionStorage(persistSessionKey: _key);
    await storage.initialize();
    expect(await storage.accessToken(), 'signed-in-since');
    expect((await SharedPreferences.getInstance()).getString(_key), isNull);
  });

  testWidgets('a key store that fails for a moment signs nobody out',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final storage = SecureSessionStorage(
        persistSessionKey: _key, secure: _ShakyKeychain());
    final ready = storage.initialize();
    await tester.pump(const Duration(seconds: 1));
    await ready;
    expect(await storage.accessToken(), 'kept-session');
  });

  test('saves, reads and removes the session in the Keychain only', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final storage = SecureSessionStorage(persistSessionKey: _key);
    await storage.initialize();
    expect(await storage.hasAccessToken(), isFalse);
    await storage.persistSession('new-session');
    expect(await storage.accessToken(), 'new-session');
    expect((await SharedPreferences.getInstance()).getString(_key), isNull);
    await storage.removePersistedSession();
    expect(await storage.hasAccessToken(), isFalse);
  });

  testWidgets('falls back to preferences when the Keychain is unavailable',
      (tester) async {
    SharedPreferences.setMockInitialValues({_key: 'legacy-session'});
    final storage = SecureSessionStorage(
        persistSessionKey: _key, secure: _BrokenKeychain());
    final ready = storage.initialize();
    await tester.pump(const Duration(seconds: 1));
    await ready;
    expect(await storage.accessToken(), 'legacy-session',
        reason: 'the user stays signed in');
    await storage.persistSession('refreshed');
    expect(
        (await SharedPreferences.getInstance()).getString(_key), 'refreshed');
    await storage.removePersistedSession();
    expect(await storage.hasAccessToken(), isFalse);
  });
}

/// Answers from the third time on.
class _ShakyKeychain extends Fake implements FlutterSecureStorage {
  int _asked = 0;
  @override
  Future<String?> read(
      {required String key,
      IOSOptions? iOptions,
      AndroidOptions? aOptions,
      LinuxOptions? lOptions,
      WebOptions? webOptions,
      MacOsOptions? mOptions,
      WindowsOptions? wOptions}) async {
    if (++_asked < 3) throw PlatformException(code: 'unavailable');
    return 'kept-session';
  }
}

class _BrokenKeychain extends Fake implements FlutterSecureStorage {
  @override
  Future<String?> read(
          {required String key,
          IOSOptions? iOptions,
          AndroidOptions? aOptions,
          LinuxOptions? lOptions,
          WebOptions? webOptions,
          MacOsOptions? mOptions,
          WindowsOptions? wOptions}) =>
      throw PlatformException(code: 'unavailable');
  @override
  Future<void> write(
          {required String key,
          required String? value,
          IOSOptions? iOptions,
          AndroidOptions? aOptions,
          LinuxOptions? lOptions,
          WebOptions? webOptions,
          MacOsOptions? mOptions,
          WindowsOptions? wOptions}) =>
      throw PlatformException(code: 'unavailable');
  @override
  Future<void> delete(
          {required String key,
          IOSOptions? iOptions,
          AndroidOptions? aOptions,
          LinuxOptions? lOptions,
          WebOptions? webOptions,
          MacOsOptions? mOptions,
          WindowsOptions? wOptions}) =>
      throw PlatformException(code: 'unavailable');
}
