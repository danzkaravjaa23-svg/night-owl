import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feed/providers/stories_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('many followed people are asked for in parts, and seen ones by id',
      () async {
    SharedPreferences.setMockInitialValues({});
    String id(int n) => '10000000-0000-4000-8000-${'$n'.padLeft(12, '0')}';
    final asked = <List<String>>[];
    final seenAsked = <String>[];
    List<String> inIds(String? filter) =>
        filter!.replaceAll(RegExp(r'^in\.\(|\)$|"'), '').split(',');
    final now = DateTime.now().toUtc();
    await Supabase.initialize(
        url: 'https://fixture.example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((r) async {
          final query = r.url.queryParameters;
          Object? body = const [];
          switch (r.url.pathSegments.last) {
            case 'follows':
              body = [
                for (var i = 1; i <= 250; i++) {'following_id': id(i)}
              ];
            case 'stories':
              expect(r.url.toString().length, lessThan(8000));
              final authors = inIds(query['user_id']);
              asked.add(authors);
              body = [
                // The first of each part has a story; the later, the newer.
                {
                  'id': 'story-${authors.first}',
                  'user_id': authors.first,
                  'media_url': 'https://example.test/a.jpg',
                  'created_at': now
                      .subtract(Duration(hours: 5 - asked.length))
                      .toIso8601String(),
                  'expires_at':
                      now.add(const Duration(hours: 9)).toIso8601String(),
                }
              ];
            case 'story_views':
              seenAsked.addAll(inIds(query['story_id']));
              body = [
                {'story_id': 'story-${id(1)}'}
              ];
          }
          return http.Response(jsonEncode(body), 200,
              request: r, headers: {'content-type': 'application/json'});
        }));
    addTearDown(Supabase.instance.dispose);
    final container = ProviderContainer(
        overrides: [sessionUserIdProvider.overrideWithValue('me')]);
    addTearDown(container.dispose);

    final rings = await container.read(storiesProvider.future);
    expect(asked.map((part) => part.length), [100, 100, 51]); // and me
    expect(rings.map((r) => r.userId), [id(201), id(101), id(1)]);
    expect(seenAsked.toSet(),
        {'story-${id(1)}', 'story-${id(101)}', 'story-${id(201)}'});
    expect(rings.map((r) => r.hasUnseenStories), [true, true, false]);
    expect(rings.last.seenIds, contains('story-${id(1)}'));
  });
}
