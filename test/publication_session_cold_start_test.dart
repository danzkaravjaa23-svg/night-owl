// Regression for the beta report "after choosing a photo the next button is
// missing": on a cold start with a still-valid saved login, supabase_flutter
// replays the saved Session and then silently swaps in an equal Session
// object (recoverSession). Draft guards compared Session *objects*, so every
// post/story draft was locked from birth: the picker tap did nothing and
// "Хуваалцах" never enabled. A failed token refresh locked them too.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/services/auth_session_identity.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';

const _owner = '00000000-0000-4000-8000-0000000000a1';

String _jwt(int expiresAt) {
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${part({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${part({'sub': _owner, 'exp': expiresAt, 'role': 'authenticated'})}.sig';
}

Map<String, dynamic> _savedSession() {
  final expiresAt = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 30 * 60;
  return {
    'access_token': _jwt(expiresAt),
    'expires_in': 1800,
    'expires_at': expiresAt,
    'refresh_token': 'fixture-refresh',
    'token_type': 'bearer',
    'user': {
      'id': _owner,
      'aud': 'authenticated',
      'role': 'authenticated',
      'created_at': '2026-11-01T00:00:00Z',
      'app_metadata': <String, dynamic>{},
      'user_metadata': <String, dynamic>{},
    },
  };
}

Future<void> _coldStart({required bool refreshFails}) async {
  SharedPreferences.setMockInitialValues(
      {'sb-fixture-auth-token': jsonEncode(_savedSession())});
  await Supabase.initialize(
    url: 'https://fixture.example.test',
    anonKey: 'fixture-public-key',
    debug: false,
    authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false, detectSessionInUri: false),
    httpClient: MockClient((request) async {
      if (request.url.path == '/auth/v1/token' && refreshFails) {
        throw http.ClientException('offline');
      }
      return http.Response('[]', 200);
    }),
  );
}

Future<void> _settle() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('real Supabase start-up', () {
    tearDown(() async => Supabase.instance.dispose());

    test('a draft opened after a cold start with a saved login is usable',
        () async {
      await _coldStart(refreshFails: false);
      final client = Supabase.instance.client;
      expect(client.auth.currentUser?.id, _owner);
      final session =
          ContentPublicationService(client: client).captureSession();
      await _settle();
      expect(session.isCurrent, isTrue,
          reason: 'the replayed saved login is the same login, not a new one');
      session.close();
    });

    test('a failed token refresh does not lock the draft', () async {
      await _coldStart(refreshFails: true);
      final client = Supabase.instance.client;
      final session =
          ContentPublicationService(client: client).captureSession();
      await _settle();
      try {
        await client.auth.refreshSession();
      } catch (_) {
        // Offline: the refresh fails and the auth stream reports an error.
      }
      await _settle();
      expect(client.auth.currentUser?.id, _owner);
      expect(session.isCurrent, isTrue,
          reason: 'a network error does not change who is signed in');
      session.close();
    });
  });

  test('sameLogin needs the same account and the same access token', () {
    final user =
        User.fromJson(_savedSession()['user'] as Map<String, dynamic>)!;
    Session session(String token) =>
        Session(accessToken: token, tokenType: 'bearer', user: user);
    expect(sameLogin(session('a'), owner: _owner, token: 'a'), isTrue);
    expect(sameLogin(session('b'), owner: _owner, token: 'a'), isFalse,
        reason: 'a fresh login of the same user has a new token');
    expect(sameLogin(session('a'), owner: 'someone-else', token: 'a'), isFalse);
    expect(sameLogin(null, owner: _owner, token: 'a'), isFalse);
  });
}
