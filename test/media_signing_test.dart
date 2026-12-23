import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/constants/app_constants.dart';
import 'package:night_owl_ub/core/services/media_access.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

String _file(String bucket, String name) =>
    '${AppConstants.backendUrl}/storage/v1/object/public/$bucket/owner/$name';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final asked = <String>[];

  setUp(() async {
    asked.clear();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
        url: 'https://example.test',
        anonKey: 'test-only-anon-key',
        debug: false,
        httpClient: MockClient((request) async {
          final body = jsonDecode(request.body) as Map;
          final path = request.url.path.split('/object/sign/').last;
          asked.add('$path ${body['paths'] ?? 'one'}');
          Map<String, Object?> answer(String bucket, String name) =>
              name.contains('secret')
                  ? {'error': 'no access', 'path': name, 'signedURL': null}
                  : {
                      'error': null,
                      'path': name,
                      'signedURL': '/object/sign/$bucket/$name?token=t'
                    };
          final many = body['paths'] as List?;
          return http.Response(
              jsonEncode(many == null
                  ? answer(
                      path.split('/').first, path.split('/').skip(1).join('/'))
                  // Not in the order they were asked in.
                  : [for (final name in many.reversed) answer(path, '$name')]),
              200,
              headers: {'content-type': 'application/json'},
              request: request);
        }),
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()));
  });
  tearDown(() => Supabase.instance.dispose());

  test('a screen of pictures asks once for each bucket, each file once',
      () async {
    final addresses = await Future.wait([
      authorizedMediaUrl(_file('posts', 'a.jpg')),
      authorizedMediaUrl(_file('posts', 'b.jpg')),
      authorizedMediaUrl(_file('avatars', 'me.jpg')),
      authorizedMediaUrl(_file('posts', 'a.jpg')),
      authorizedMediaUrl('https://elsewhere.test/c.jpg'),
    ]);
    expect(asked,
        ['posts [owner/a.jpg, owner/b.jpg]', 'avatars/owner/me.jpg one']);
    expect(addresses[0], contains('/object/sign/posts/owner/a.jpg?token=t'));
    expect(addresses[1], contains('/object/sign/posts/owner/b.jpg?token=t'));
    expect(addresses[2], contains('/object/sign/avatars/owner/me.jpg?token=t'));
    expect(addresses[3], addresses[0]);
    expect(addresses[4], 'https://elsewhere.test/c.jpg');
    // The next moment is a new question.
    await authorizedMediaUrl(_file('posts', 'a.jpg'));
    expect(asked, hasLength(3));
  });

  test('a file I may not see fails alone', () async {
    final mine = authorizedMediaUrl(_file('posts', 'a.jpg'));
    final secret = authorizedMediaUrl(_file('posts', 'secret.jpg'));
    await expectLater(secret, throwsStateError);
    expect(await mine, contains('a.jpg?token=t'));
  });
}
