import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/constants/app_constants.dart';
import 'package:night_owl_ub/core/constants/stickers.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feed/providers/stories_provider.dart';
import 'package:night_owl_ub/features/feed/screens/story_viewer_screen.dart';
import 'package:night_owl_ub/features/feed/services/hashtags.dart';
import 'package:night_owl_ub/features/feed/widgets/story_sticker.dart';
import 'package:night_owl_ub/features/notifications/screens/notifications_screen.dart';
import 'package:night_owl_ub/features/profile/services/people_service.dart';
import 'package:night_owl_ub/models/story.dart';
import 'package:night_owl_ub/models/user_profile.dart';

const _me = 'me', _friend = 'friend';

class _People extends PeopleService {
  @override
  Future<List<PersonRow>> following(String me, {int limit = 100}) async => [
        {'id': _friend, 'username': 'uyangaa', 'full_name': 'Уянга'},
        {'id': 'other', 'username': 'bat', 'full_name': null},
      ];
  @override
  Future<List<PersonRow>> search(String query, String me,
          {int limit = 30}) async =>
      const [];
  @override
  Future<List<PersonRow>> named(Iterable<String> usernames) async => [
        for (final name in usernames)
          if (name == 'sara') {'id': 'sara-id', 'username': 'sara'}
      ];
}

Story _story(String id,
        {String owner = _me,
        String? caption,
        Map<String, String> people = const {},
        String? place}) =>
    Story(
        id: id,
        userId: owner,
        // Stays offline: the signing request fails in the mock client.
        mediaUrl:
            '${AppConstants.backendUrl}/storage/v1/object/public/stories/$owner/$id.jpg',
        caption: caption,
        duration: 5,
        mentions: people.keys.toList(),
        mentionNames: people,
        venueRef: place,
        venueName: place,
        expiresAt: DateTime.now().add(const Duration(hours: 12)),
        createdAt: DateTime.now().subtract(const Duration(minutes: 5)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sent = <http.Request>[];
  late Map<String, Object?> answers;

  setUp(() async {
    sent.clear();
    answers = {};
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
        url: 'https://example.test',
        anonKey: 'test-only-anon-key',
        debug: false,
        httpClient: MockClient((request) async {
          http.Response json(Object? body, [int status = 200]) =>
              http.Response(jsonEncode(body), status,
                  headers: {'content-type': 'application/json; charset=utf-8'},
                  request: request);
          final path = request.url.path;
          if (path == '/auth/v1/token') {
            final payload = base64Url
                .encode(utf8.encode(jsonEncode({
                  'sub': _me,
                  'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
                })))
                .replaceAll('=', '');
            return json({
              'access_token': 'fixture.$payload.fixture',
              'refresh_token': 'fixture-refresh',
              'token_type': 'bearer',
              'expires_in': 3600,
              'user': {
                'id': _me,
                'aud': 'authenticated',
                'created_at': '2026-11-01T00:00:00Z'
              },
            });
          }
          final key = '${request.method} ${path.split('/').last}';
          if (answers.containsKey(key)) {
            sent.add(request);
            final answer = answers[key];
            return answer is int
                ? json({'message': 'no', 'code': '$answer'}, answer)
                : json(answer);
          }
          return json({'message': 'offline fixture'}, 400);
        }),
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            SystemChannels.platform, (call) async => null);
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    await Supabase.instance.dispose();
  });

  final viewer = find.byType(StoryViewerScreen);
  Finder key(String name) => find.byKey(ValueKey(name));

  // The story's bar, also while a profile covers the viewer.
  double progress(WidgetTester tester) => tester
      .widget<FractionallySizedBox>(find.descendant(
          of: find.byType(StoryViewerScreen, skipOffstage: false),
          matching: find.byType(FractionallySizedBox, skipOffstage: false),
          skipOffstage: false))
      .widthFactor!;

  Future<void> step(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await step(tester);
  }

  Future<void> open(WidgetTester tester, List<Story> stories) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => Supabase.instance.client.auth
        .signInWithPassword(email: 'a@b.test', password: 'fixture'));
    final router = GoRouter(routes: [
      GoRoute(
          path: '/',
          builder: (context, _) => Scaffold(
              body: TextButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(
                          builder: (_) => StoryViewerScreen(rings: [
                                StoryRing(
                                    userId: stories.first.userId,
                                    author: UserProfile(
                                        id: stories.first.userId,
                                        username: 'owner'),
                                    stories: stories)
                              ]))),
                  child: const Text('home')))),
      GoRoute(
          path: '/creator/:id',
          builder: (_, state) => Scaffold(
              appBar: AppBar(),
              body: Text('profile-${state.pathParameters['id']}'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(overrides: [
      sessionUserIdProvider.overrideWith((ref) => _me),
      peopleServiceProvider.overrideWithValue(_People()),
    ], child: MaterialApp.router(routerConfig: router)));
    await tap(tester, find.text('home'));
    addTearDown(() => tester.pumpWidget(const SizedBox()));
    expect(viewer, findsOneWidget);
  }

  test('the names after an @ are read from the words', () {
    expect(mentionsIn('Сайн уу @Sara, @bat.b! a@mail.mn #party'),
        ['sara', 'bat.b']);
    expect(mentionsIn('үг'), isEmpty);
  });

  testWidgets('deleting one of two leaves the other on the screen',
      (tester) async {
    answers['DELETE stories'] = [
      {'id': 'one'}
    ];
    await open(tester,
        [_story('one', caption: 'Эхний'), _story('two', caption: 'Хоёр дахь')]);
    await tap(tester, key('story-menu'));
    await tap(tester, key('story-delete'));
    // Nothing happens before it is confirmed.
    expect(sent, isEmpty);
    await tap(tester, find.text('Болих'));
    expect(sent, isEmpty);
    expect(find.text('Эхний', findRichText: true), findsOneWidget);

    await tap(tester, key('story-menu'));
    await tap(tester, key('story-delete'));
    await tap(tester, key('story-delete-confirm'));
    expect(sent.single.url.queryParameters, containsPair('id', 'eq.one'));
    expect(sent.single.url.queryParameters, containsPair('user_id', 'eq.$_me'));
    expect(find.text('Эхний', findRichText: true), findsNothing);
    expect(find.text('Хоёр дахь', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('who saw it: a list that did not come can be asked for again',
      (tester) async {
    await open(tester, [_story('one')]);
    await tap(tester, key('story-viewers'));
    expect(find.text('Ачаалж чадсангүй'), findsOneWidget);

    answers['POST story_viewers'] = [
      {'viewer_id': 'v1', 'username': 'bolor', 'avatar_url': null}
    ];
    await tap(tester, key('story-viewers-retry'));
    expect(find.text('Ачаалж чадсангүй'), findsNothing);
    expect(find.text('1 хүн үзсэн'), findsOneWidget);
    expect(find.text('bolor'), findsOneWidget);
    expect(jsonDecode(sent.single.body), {'p_story': 'one'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('who saw it: a name narrows the list, a row opens the profile '
      'and the story waits for it', (tester) async {
    answers['POST story_viewers'] = [
      {'viewer_id': 'v1', 'username': 'bolor', 'avatar_url': null},
      {'viewer_id': 'v2', 'username': 'saraa', 'avatar_url': null},
    ];
    await open(tester, [_story('one')]);
    await tap(tester, key('story-viewers'));
    final paused = progress(tester);

    await tester.enterText(key('story-viewers-search'), 'SAR');
    await step(tester);
    expect(find.text('saraa'), findsOneWidget);
    expect(find.text('bolor'), findsNothing);
    // The count stays everyone who saw it.
    expect(find.text('2 хүн үзсэн'), findsOneWidget);
    await tester.enterText(key('story-viewers-search'), 'zz');
    await step(tester);
    expect(find.text('Олдсонгүй'), findsOneWidget);
    await tester.enterText(key('story-viewers-search'), 'sar');
    await step(tester);

    await tap(tester, find.text('saraa'));
    expect(find.text('profile-v2'), findsOneWidget);
    // Longer than the story: it neither runs on nor takes the profile away.
    await tester.pump(const Duration(seconds: 8));
    expect(find.text('profile-v2'), findsOneWidget);
    expect(progress(tester), paused);

    await tester.pageBack();
    await step(tester);
    expect(viewer, findsOneWidget);
    expect(progress(tester), greaterThan(paused));
    expect(tester.takeException(), isNull);
  });

  testWidgets('deleting the only one closes the viewer', (tester) async {
    answers['DELETE stories'] = [
      {'id': 'one'}
    ];
    await open(tester, [_story('one')]);
    await tap(tester, key('story-menu'));
    await tap(tester, key('story-delete'));
    await tap(tester, key('story-delete-confirm'));
    expect(viewer, findsNothing);
    expect(find.text('Story устлаа'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a story that could not be deleted stays', (tester) async {
    // The server answers, but no row was deleted.
    answers['DELETE stories'] = const [];
    await open(tester, [_story('one', caption: 'Үлдэнэ')]);
    await tap(tester, key('story-menu'));
    await tap(tester, key('story-delete'));
    await tap(tester, key('story-delete-confirm'));
    expect(find.text('Устгаж чадсангүй. Дахин оролдоно уу.'), findsOneWidget);
    expect(find.text('Үлдэнэ', findRichText: true), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('words, place and people can be changed', (tester) async {
    answers['POST edit_story'] = 'approved';
    await open(tester, [
      _story('one',
          caption: joinStoryCaption('Хуучин', kOwlStickers.first),
          people: {'old': 'Хуучин найз'},
          place: 'sugar')
    ]);
    await tap(tester, key('story-menu'));
    await tap(tester, key('story-edit'));
    // The sticker line is not shown as words.
    expect(tester.widget<TextField>(key('story-edit-words')).controller!.text,
        'Хуучин');
    await tester.enterText(key('story-edit-words'), 'Шинэ үг @sara');
    await tap(tester, find.byTooltip('Байршлыг хасах'));
    await tap(tester, find.byTooltip('Хасах'));
    await tap(tester, key('story-edit-tag'));
    expect(find.text('uyangaa'), findsOneWidget);
    await tap(tester, key('mention-$_friend'));
    await tap(tester, key('story-edit-save'));

    final body = jsonDecode(sent.single.body) as Map;
    expect(body, {
      'p_story': 'one',
      'p_caption': 'Шинэ үг @sara\n${kOwlStickers.first}',
      'p_venue': null,
      'p_mentions': [_friend, 'sara-id'],
    });
    // The open story shows the change at once.
    expect(find.text('Шинэ үг @sara', findRichText: true), findsOneWidget);
    expect(key('story-mention-$_friend'), findsOneWidget);
    expect(key('story-mention-sara-id'), findsOneWidget);
    expect(find.text('sugar'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a change that was not saved can be tried again', (tester) async {
    answers['POST edit_story'] = 500;
    await open(tester, [_story('one', caption: 'Хуучин')]);
    await tap(tester, key('story-menu'));
    await tap(tester, key('story-edit'));
    await tester.enterText(key('story-edit-words'), 'Шинэ');
    await tap(tester, key('story-edit-save'));
    expect(find.text('Хадгалж чадсангүй. Дахин оролдоно уу.'), findsOneWidget);
    answers['POST edit_story'] = 'approved';
    await tap(tester, key('story-edit-save'));
    expect(key('story-edit-save'), findsNothing);
    expect(find.text('Шинэ', findRichText: true), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets("a friend's story: names open profiles, no menu of mine",
      (tester) async {
    await open(tester, [
      _story('one', owner: 'author', people: {
        for (var i = 1; i <= 6; i++) 'p$i': 'нэр$i',
      })
    ]);
    expect(key('story-menu'), findsNothing);
    expect(find.text('нэр4'), findsOneWidget);
    expect(find.text('нэр5'), findsNothing);
    await tap(tester, key('story-mentions-more'));
    expect(find.text('+2'), findsNothing);
    await tap(tester, key('story-mention-p6'));
    expect(find.text('profile-p6'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the notice that I was tagged opens that story', (tester) async {
    answers['GET notifications'] = [
      {
        'id': 'notice',
        'type': 'mention',
        'story_id': 'one',
        'is_read': true,
        'message': 'ana таныг story-доо тэмдэглэлээ',
        'created_at': '2026-12-17T00:00:00Z',
        'profiles': {'id': 'author', 'username': 'ana', 'avatar_url': null},
      }
    ];
    answers['GET stories'] = const [];
    await tester.runAsync(() => Supabase.instance.client.auth
        .signInWithPassword(email: 'a@b.test', password: 'fixture'));
    await tester.pumpWidget(ProviderScope(
        overrides: [sessionUserIdProvider.overrideWith((ref) => _me)],
        child: const MaterialApp(home: NotificationsScreen())));
    await step(tester);
    final row =
        find.textContaining('таныг story-доо тэмдэглэлээ', findRichText: true);
    await tap(tester, row);
    expect(
        find.text('Энэ story дууссан эсвэл устгагдсан байна'), findsOneWidget);
    expect(viewer, findsNothing);

    answers['GET stories'] = [
      {
        'id': 'one',
        'user_id': 'author',
        'media_url':
            '${AppConstants.backendUrl}/storage/v1/object/public/stories/author/one.jpg',
        'caption': 'Энэ чинь чи',
        'expires_at':
            DateTime.now().add(const Duration(hours: 2)).toIso8601String(),
        'profiles': {'id': 'author', 'username': 'ana'},
      }
    ];
    await tap(tester, row);
    expect(viewer, findsOneWidget);
    expect(find.text('Энэ чинь чи', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  test('a story opens by itself with the names of the tagged', () async {
    final row = {
      'id': 'one',
      'user_id': 'author',
      'media_url': 'https://media.test/one.jpg',
      'mentions': [_me, 'gone'],
      'expires_at':
          DateTime.now().add(const Duration(hours: 2)).toIso8601String(),
      'profiles': {'id': 'author', 'username': 'ana'},
    };
    answers['GET stories'] = [row];
    answers['GET profiles'] = [
      {'id': _me, 'username': 'user_1a2b3c4d', 'full_name': 'Натсэ'}
    ];
    final ring = (await StoryService.ring('one'))!;
    expect(ring.author.username, 'ana');
    expect(ring.stories.single.mentions, [_me, 'gone']);
    expect(ring.stories.single.mentionNames.keys, [_me]);
    // The names are a nicety: without them the story still opens.
    answers['GET profiles'] = 500;
    expect(
        (await StoryService.ring('one'))!.stories.single.mentionNames, isEmpty);
    answers['GET stories'] = const [];
    expect(await StoryService.ring('one'), isNull);
  });
}
