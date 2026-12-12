import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feed/services/saved_collections_service.dart';

const me = '10000000-0000-0000-0000-000000000001';
const other = '10000000-0000-0000-0000-000000000002';
const coffee = '30000000-0000-4000-8000-000000000001';
const night = '30000000-0000-4000-8000-000000000002';
const postA = '40000000-0000-4000-8000-000000000001';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<http.Request> requests;
  late Future<http.Response> Function(http.Request) respond;
  late SavedCollectionsService service;

  http.Response json(http.Request request, Object? data, [int status = 200]) =>
      http.Response(jsonEncode(data), status,
          headers: {'content-type': 'application/json'}, request: request);
  http.Response postgrestError(http.Request request, String code,
          [int status = 400]) =>
      json(request, {'code': code, 'message': 'fixture $code', 'details': null},
          status);
  http.Response noContent(http.Request request, [int status = 201]) =>
      http.Response('', status, request: request);
  Matcher fails(String code) => throwsA(
      isA<SavedCollectionsFailure>().having((e) => e.code, 'code', code));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    requests = [];
    respond = (request) async => json(request, []);
    await Supabase.initialize(
        url: 'https://example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((request) async {
          if (request.url.path == '/auth/v1/token') {
            final payload = base64Url
                .encode(utf8.encode(jsonEncode({
                  'sub': me,
                  'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600
                })))
                .replaceAll('=', '');
            return json(request, {
              'access_token': 'fixture.$payload.fixture',
              'refresh_token': 'fixture-refresh',
              'token_type': 'bearer',
              'expires_in': 3600,
              'user': {
                'id': me,
                'aud': 'authenticated',
                'created_at': '2026-11-29T00:00:00Z'
              }
            });
          }
          requests.add(request);
          return respond(request);
        }));
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-password');
    requests.clear();
    service = SavedCollectionsService();
  });
  tearDown(() async {
    await Supabase.instance.dispose();
  });

  ProviderContainer signedIn() {
    final container = ProviderContainer(
        overrides: [sessionUserIdProvider.overrideWithValue(me)]);
    addTearDown(container.dispose);
    return container;
  }

  group('list', () {
    test('asks for own collections newest first with counts and four covers',
        () async {
      respond = (r) async => json(r, [
            {
              'id': coffee,
              'name': 'Өглөөний кофе',
              'updated_at': '2026-11-29T10:00:00.123456+00:00',
              'items': [
                {'count': 5}
              ],
              'latest': [
                for (final n in [5, 4, 3, 2, 1])
                  {
                    'post_id': 'post-$n',
                    'created_at': '2026-11-2${n}T00:00:00+00:00'
                  }
              ],
            },
            {
              'id': night,
              'name': 'Шөнө',
              'updated_at': '2026-11-28T09:00:00+00:00',
              'items': [
                {'count': 0}
              ],
              'latest': [],
            },
            // A catch-all mock may answer with post-shaped rows: skip them.
            {
              'id': postA,
              'user_id': other,
              'created_at': '2026-11-29T00:00:00+00:00'
            },
          ]);

      final collections = await service.list();

      final request = requests.single;
      expect(request.method, 'GET');
      expect(request.url.path, '/rest/v1/saved_collections');
      expect(request.url.queryParameters, {
        'select': 'id,name,updated_at,items:saved_collection_posts(count),'
            'latest:saved_collection_posts(post_id,created_at)',
        'user_id': 'eq.$me',
        'order': 'updated_at.desc.nullslast,id.desc.nullslast',
        'latest.order': 'created_at.desc.nullslast,post_id.desc.nullslast',
        'latest.limit': '4',
      });
      expect(collections.map((c) => c.id), [coffee, night]);
      final first = collections.first;
      expect(first.name, 'Өглөөний кофе');
      expect(first.postCount, 5);
      expect(first.updatedAt, DateTime.utc(2026, 11, 29, 10, 0, 0, 123, 456));
      expect(first.coverPostIds, ['post-5', 'post-4', 'post-3', 'post-2']);
      expect(collections.last.postCount, 0);
      expect(collections.last.coverPostIds, isEmpty);

      final renamed = first.copyWith(name: 'Кофе', postCount: 6);
      expect(renamed.id, coffee);
      expect(renamed.name, 'Кофе');
      expect(renamed.postCount, 6);
      expect(renamed.coverPostIds, first.coverPostIds);
    });

    test('provider exposes the available list for the session user', () async {
      respond = (r) async => json(r, [
            {
              'id': coffee,
              'name': 'Кофе',
              'updated_at': '2026-11-29T10:00:00+00:00',
              'items': [
                {'count': 1}
              ],
              'latest': [
                {'post_id': postA, 'created_at': '2026-11-29T10:00:00+00:00'}
              ],
            }
          ]);
      final state = await signedIn().read(savedCollectionsProvider.future);
      expect(
          state,
          isA<SavedCollectionsAvailable>().having(
              (s) => s.collections.single.coverPostIds, 'covers', [postA]));
    });

    test('signed-out provider is an empty available list without requests',
        () async {
      final container = ProviderContainer(
          overrides: [sessionUserIdProvider.overrideWithValue(null)]);
      addTearDown(container.dispose);
      final state = await container.read(savedCollectionsProvider.future);
      expect(
          state,
          isA<SavedCollectionsAvailable>()
              .having((s) => s.collections, 'collections', isEmpty));
      expect(await container.read(postCollectionIdsProvider(postA).future),
          isEmpty);
      expect(requests, isEmpty);
    });
  });

  group('create', () {
    test('sends the trimmed name for the current user', () async {
      respond = (r) async => json(
          r,
          {
            'id': coffee,
            'name': 'Кофе шоп',
            'updated_at': '2026-11-29T10:00:00+00:00'
          },
          201);

      final created = await service.create('  Кофе шоп \n');

      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url.path, '/rest/v1/saved_collections');
      expect(request.url.queryParameters, {'select': 'id,name,updated_at'});
      expect(request.headers['accept'], 'application/vnd.pgrst.object+json');
      expect(jsonDecode(request.body), {'user_id': me, 'name': 'Кофе шоп'});
      expect(created.id, coffee);
      expect(created.name, 'Кофе шоп');
      expect(created.postCount, 0);
      expect(created.coverPostIds, isEmpty);
      expect(created.updatedAt, DateTime.utc(2026, 11, 29, 10));
    });

    test('maps the unique-name violation 23505 to duplicate', () async {
      respond = (r) async => postgrestError(r, '23505', 409);
      await expectLater(
          service.create('Кофе'),
          throwsA(isA<SavedCollectionsFailure>()
              .having((e) => e.code, 'code', 'duplicate')
              .having((e) => e.message, 'message',
                  'Ийм нэртэй цуглуулга аль хэдийн байна')));
      expect(requests, hasLength(1));
    });

    test('invalid names are rejected before any request', () async {
      await expectLater(service.create('   '), fails('invalid'));
      await expectLater(service.create('я' * 41), fails('invalid'));
      await expectLater(service.rename(coffee, ''), fails('invalid'));
      expect(requests, isEmpty);
    });
  });

  group('availability and failures', () {
    for (final code in ['PGRST205', '42P01']) {
      test('missing backend ($code) is unavailable, not an error', () async {
        respond = (r) async => postgrestError(r, code, 404);

        await expectLater(
            service.list(), throwsA(isA<SavedCollectionsUnavailable>()));
        await expectLater(service.create('Кофе'),
            throwsA(isA<SavedCollectionsUnavailable>()));
        final container = signedIn();
        expect(await container.read(savedCollectionsProvider.future),
            isA<SavedCollectionsUnavailableState>());
        expect(await container.read(postCollectionIdsProvider(postA).future),
            isEmpty);
        expect(const SavedCollectionsUnavailable().toString(),
            savedCollectionsUnavailableText);
      });
    }

    test('a permission failure stays a retryable provider error', () async {
      respond = (r) async => postgrestError(r, '42501', 403);
      final container = signedIn();
      await expectLater(
          container.read(savedCollectionsProvider.future), fails('forbidden'));
      expect(container.read(savedCollectionsProvider).hasError, isTrue);
    });

    test('database codes map to precise Mongolian failures', () async {
      const cases = {
        '42501': ('forbidden', 'Энэ үйлдлийг хийх эрх алга'),
        '54000': ('limit', 'Цуглуулга 100-аас олон байж болохгүй'),
        '22023': ('invalid', 'Нэр 1-40 тэмдэгт байна'),
        '23514': ('invalid', 'Нэр 1-40 тэмдэгт байна'),
        '23503': ('not_found', 'Цуглуулга олдсонгүй'),
        '22P02': ('not_found', 'Цуглуулга олдсонгүй'),
        'PGRST116': ('network', 'Холбогдож чадсангүй. Дахин оролдоорой.'),
        'XX000': ('network', 'Холбогдож чадсангүй. Дахин оролдоорой.'),
      };
      for (final entry in cases.entries) {
        respond = (r) async => postgrestError(r, entry.key);
        await expectLater(
            service.create('Кофе'),
            throwsA(isA<SavedCollectionsFailure>()
                .having((e) => e.code, 'code', entry.value.$1)
                .having((e) => e.message, 'message', entry.value.$2)),
            reason: entry.key);
      }
    });

    test('a transport failure is a network failure', () async {
      respond = (r) async => throw http.ClientException('offline', r.url);
      await expectLater(service.create('Кофе'), fails('network'));
    });

    testWidgets('a request that never answers fails after 15 seconds',
        (tester) async {
      final pending = Completer<http.Response>();
      http.Request? held;
      respond = (r) {
        held = r;
        return pending.future;
      };
      Object? failure;
      var settled = false;
      unawaited(
          service.list().then<void>((_) => settled = true, onError: (Object e) {
        failure = e;
        settled = true;
      }));
      await tester.pump();
      await tester.pump(const Duration(seconds: 14));
      expect(settled, isFalse);
      await tester.pump(const Duration(seconds: 2));
      final observed = failure;
      pending.complete(json(held!, []));
      await tester.pump();
      expect(
          observed,
          isA<SavedCollectionsFailure>()
              .having((e) => e.code, 'code', 'network'));
    });
  });

  group('memberships', () {
    test('addPost saves the post before adding it to the collection', () async {
      respond = (r) async => noContent(r);

      await service.addPost(coffee, postA);

      expect(requests.map((r) => r.url.path),
          ['/rest/v1/saved_posts', '/rest/v1/saved_collection_posts']);
      final save = requests.first;
      expect(save.method, 'POST');
      expect(save.url.queryParameters, {'on_conflict': 'user_id,post_id'});
      expect(save.headers['prefer'], 'resolution=ignore-duplicates');
      expect(jsonDecode(save.body), {'user_id': me, 'post_id': postA});
      final member = requests.last;
      expect(member.method, 'POST');
      expect(
          member.url.queryParameters, {'on_conflict': 'collection_id,post_id'});
      expect(member.headers['prefer'], 'resolution=ignore-duplicates');
      expect(jsonDecode(member.body),
          {'collection_id': coffee, 'user_id': me, 'post_id': postA});
    });

    test('addPost does not add a membership when the save fails', () async {
      respond = (r) async => postgrestError(r, '42501', 403);
      await expectLater(service.addPost(coffee, postA), fails('forbidden'));
      expect(requests.single.url.path, '/rest/v1/saved_posts');
    });

    test('removePost deletes only the membership row', () async {
      respond = (r) async => noContent(r, 204);

      await service.removePost(coffee, postA);

      final request = requests.single;
      expect(request.method, 'DELETE');
      expect(request.url.path, '/rest/v1/saved_collection_posts');
      expect(request.url.queryParameters, {
        'collection_id': 'eq.$coffee',
        'post_id': 'eq.$postA',
        'user_id': 'eq.$me',
      });
    });

    test('collectionIdsForPost returns my collections holding the post',
        () async {
      respond = (r) async => json(r, [
            {'collection_id': coffee},
            {'collection_id': night},
          ]);

      expect(await service.collectionIdsForPost(postA), {coffee, night});

      final request = requests.single;
      expect(request.url.path, '/rest/v1/saved_collection_posts');
      expect(request.url.queryParameters, {
        'select': 'collection_id',
        'user_id': 'eq.$me',
        'post_id': 'eq.$postA',
      });
      requests.clear();
      expect(await signedIn().read(postCollectionIdsProvider(postA).future),
          {coffee, night});
    });
  });

  group('rename and delete', () {
    test('a write that changes no row is not_found', () async {
      respond = (r) async => json(r, []);

      await expectLater(
          service.rename(coffee, ' Шинэ нэр '), fails('not_found'));
      final patch = requests.single;
      expect(patch.method, 'PATCH');
      expect(patch.url.path, '/rest/v1/saved_collections');
      expect(patch.url.queryParameters,
          {'id': 'eq.$coffee', 'user_id': 'eq.$me', 'select': 'id'});
      expect(jsonDecode(patch.body), {'name': 'Шинэ нэр'});

      requests.clear();
      await expectLater(service.delete(coffee), fails('not_found'));
      final delete = requests.single;
      expect(delete.method, 'DELETE');
      expect(delete.url.path, '/rest/v1/saved_collections');
      expect(delete.url.queryParameters,
          {'id': 'eq.$coffee', 'user_id': 'eq.$me', 'select': 'id'});
    });

    test('a confirmed row completes the write', () async {
      respond = (r) async => json(r, [
            {'id': coffee}
          ]);
      await service.rename(coffee, 'Шинэ нэр');
      await service.delete(coffee);
      expect(requests.map((r) => r.method), ['PATCH', 'DELETE']);
    });
  });

  group('postIds', () {
    Map<String, String> row(String id, String at) =>
        {'post_id': id, 'created_at': '2026-11-29T$at+00:00'};

    test('pages newest first with a whole-millisecond cursor', () async {
      final pages = [
        [
          row('p1', '10:00:05.000100'),
          row('p2', '10:00:04.250999'),
          row('p3', '10:00:03.123456'),
          row('p4', '10:00:02'),
        ],
        [
          row('p4', '10:00:02'),
          row('p5', '10:00:01.5'),
        ],
      ];
      respond = (r) async => json(r, pages.removeAt(0));

      final first = await service.postIds(coffee, limit: 3);

      expect(first.postIds, ['p1', 'p2', 'p3']);
      expect(first.nextBefore, DateTime.utc(2026, 11, 29, 10, 0, 3, 123));
      final request = requests.single;
      expect(request.url.path, '/rest/v1/saved_collection_posts');
      expect(request.url.queryParameters, {
        'select': 'post_id,created_at',
        'collection_id': 'eq.$coffee',
        'user_id': 'eq.$me',
        'order': 'created_at.desc.nullslast,post_id.desc.nullslast',
        'limit': '4',
      });

      requests.clear();
      final second =
          await service.postIds(coffee, before: first.nextBefore, limit: 3);

      expect(second.postIds, ['p4', 'p5']);
      expect(second.nextBefore, isNull);
      expect(requests.single.url.queryParametersAll['created_at'],
          ['lt.2026-11-29T10:00:03.123Z']);
    });

    test('a page never ends inside one millisecond', () async {
      respond = (r) async => json(r, [
            row('p1', '10:00:05'),
            row('p2', '10:00:04.900'),
            row('p3', '10:00:04.123456'),
            row('p4', '10:00:04.123001'),
          ]);

      final page = await service.postIds(coffee, limit: 3);

      // p3 and p4 share 10:00:04.123, so both move to the next page.
      expect(page.postIds, ['p1', 'p2']);
      expect(page.nextBefore, DateTime.utc(2026, 11, 29, 10, 0, 4, 124));
    });

    test('more than a page inside one millisecond is returned whole', () async {
      final bucket = [
        row('p3', '10:00:04.123900'),
        row('p2', '10:00:04.123500'),
        row('p1', '10:00:04.123100'),
      ];
      final pages = [bucket, bucket];
      respond = (r) async => json(r, pages.removeAt(0));

      final page = await service.postIds(coffee, limit: 2);

      expect(page.postIds, ['p3', 'p2', 'p1']);
      expect(page.nextBefore, DateTime.utc(2026, 11, 29, 10, 0, 4, 123));
      expect(requests, hasLength(2));
      expect(requests.last.url.queryParametersAll['created_at'], [
        'gte.2026-11-29T10:00:04.123Z',
        'lt.2026-11-29T10:00:04.124Z',
      ]);
      expect(requests.last.url.queryParameters.containsKey('limit'), isFalse);
    });
  });

  test('signed out: reads are empty and writes ask to sign in', () async {
    final transport = <http.Request>[];
    final client = SupabaseClient('https://example.test', 'fixture-public-key',
        httpClient: MockClient((r) async {
      transport.add(r);
      return json(r, []);
    }), authOptions: const AuthClientOptions(autoRefreshToken: false));
    addTearDown(client.dispose);
    final signedOut = SavedCollectionsService(client: client);

    expect(await signedOut.list(), isEmpty);
    expect(await signedOut.collectionIdsForPost(postA), isEmpty);
    final page = await signedOut.postIds(coffee);
    expect(page.postIds, isEmpty);
    expect(page.nextBefore, isNull);
    for (final write in <Future<Object?> Function()>[
      () => signedOut.create('Кофе'),
      () => signedOut.rename(coffee, 'Кофе'),
      () => signedOut.delete(coffee),
      () => signedOut.addPost(coffee, postA),
      () => signedOut.removePost(coffee, postA),
    ]) {
      await expectLater(
          write(),
          throwsA(isA<SavedCollectionsFailure>()
              .having((e) => e.code, 'code', 'signed_out')
              .having((e) => e.message, 'message', 'Нэвтэрнэ үү')));
    }
    expect(transport, isEmpty);
    expect(requests, isEmpty);
  });

  test('collection names are trimmed and limited to 40 characters', () {
    const empty = 'Нэр оруулна уу';
    const tooLong = 'Нэр 40 тэмдэгтээс ихгүй байна';
    expect(validateCollectionName(''), empty);
    expect(validateCollectionName('   \n\t '), empty);
    expect(validateCollectionName('Өглөөний кофе'), isNull);
    expect(validateCollectionName('  ${'ө' * 40}  '), isNull);
    expect(validateCollectionName('ө' * 41), tooLong);
    expect(validateCollectionName('a' * 40), isNull);
    expect(validateCollectionName('a' * 41), tooLong);
    // Graphemes, like TextField.maxLength: 40 skin-tone emoji fit.
    const thumbs = '\u{1F44D}\u{1F3FD}';
    expect(validateCollectionName(thumbs * 40), isNull);
    expect(validateCollectionName(thumbs * 41), tooLong);
    // Never more than the server's 120 code points (7 per family emoji).
    const family = '\u{1F468}‍\u{1F469}‍\u{1F467}‍\u{1F466}';
    expect(validateCollectionName(family * 17), isNull);
    expect(validateCollectionName(family * 18), tooLong);
    expect(savedCollectionNameMax, 40);
    expect(savedCollectionsMax, 100);
  });
}
