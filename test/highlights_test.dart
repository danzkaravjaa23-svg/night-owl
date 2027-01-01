import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/constants/app_constants.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/app_fonts.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feed/screens/highlight_edit_screen.dart';
import 'package:night_owl_ub/features/feed/screens/story_viewer_screen.dart';
import 'package:night_owl_ub/features/feed/services/close_friends.dart';
import 'package:night_owl_ub/features/feed/services/highlights.dart';
import 'package:night_owl_ub/features/feed/widgets/highlights_row.dart';
import 'package:night_owl_ub/features/profile/screens/close_friends_screen.dart';
import 'package:night_owl_ub/features/profile/services/people_service.dart';
import 'package:night_owl_ub/models/story.dart';
import 'package:night_owl_ub/models/user_profile.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _me = 'me';

Story _story(String id, {String owner = _me, bool close = false}) => Story(
    id: id,
    userId: owner,
    // Stays offline: the signing request fails in the mock client.
    mediaUrl:
        '${AppConstants.backendUrl}/storage/v1/object/public/stories/$owner/$id.jpg',
    duration: 5,
    closeFriends: close,
    expiresAt: DateTime.now().add(const Duration(hours: 3)),
    createdAt: DateTime(2026, 11, 7, 21));

class _Highlights extends HighlightsService {
  final kept = <StoryHighlight>[];
  final saved = <String>[];
  Object? refuse;

  /// What saving waits for.
  Completer<void>? hold;
  int _next = 0;

  @override
  Future<List<StoryHighlight>> of(String userId) async => [...kept];
  @override
  Future<List<Story>> stories(StoryHighlight highlight) async =>
      [for (final id in highlight.storyIds) _story(id)];
  @override
  Future<List<Story>> mine(String me) async =>
      [_story('one'), _story('two'), _story('three')];
  @override
  Future<void> save(
      {String? id,
      required String title,
      required List<String> stories}) async {
    await hold?.future;
    if (refuse != null) throw refuse!;
    saved.add('$id $title $stories');
    kept
      ..removeWhere((highlight) => highlight.id == id)
      ..add(_kept(id ?? 'new${++_next}', title, stories));
  }

  @override
  Future<void> delete(String id) async =>
      kept.removeWhere((highlight) => highlight.id == id);
}

StoryHighlight _kept(String id, String title, List<String> stories) =>
    StoryHighlight(id: id, title: title, items: [
      for (final story in stories)
        {'id': story, 'media_url': '', 'media_type': 'video'}
    ]);

class _Friends extends CloseFriendsService {
  final on = <String>['bat'];
  bool fail = false;
  Completer<void>? hold;
  @override
  Future<List<PersonRow>> all() async => [
        for (final id in on) {'id': id, 'username': id}
      ];
  @override
  Future<void> set(String id, {required bool on}) async {
    await hold?.future;
    if (fail) throw StateError('offline');
    on ? this.on.add(id) : this.on.remove(id);
  }
}

class _People extends PeopleService {
  @override
  Future<List<PersonRow>> following(String me, {int limit = 100}) async => [
        {'id': 'bat', 'username': 'bat'},
        {'id': 'sara', 'username': 'sara', 'full_name': 'Сараа'},
      ];
  @override
  Future<List<PersonRow>> search(String query, String me,
          {int limit = 30}) async =>
      [
        {'id': 'uyangaa', 'username': 'uyangaa'}
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppFonts.configure();
  late _Highlights highlights;
  late _Friends friends;

  setUp(() async {
    highlights = _Highlights();
    friends = _Friends();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
        url: 'https://example.test',
        anonKey: 'test-only-anon-key',
        debug: false,
        httpClient: MockClient((request) async {
          http.Response json(Object body, int status) =>
              http.Response(jsonEncode(body), status,
                  headers: {'content-type': 'application/json'},
                  request: request);
          if (request.url.path != '/auth/v1/token') {
            return json({'message': 'offline'}, 400);
          }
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
          }, 200);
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

  Finder key(String name) => find.byKey(ValueKey(name));

  Future<void> step(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await step(tester);
  }

  Future<void> show(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => Supabase.instance.client.auth
        .signInWithPassword(email: 'a@b.test', password: 'fixture'));
    await tester.pumpWidget(ProviderScope(overrides: [
      sessionUserIdProvider.overrideWith((ref) => _me),
      highlightsServiceProvider.overrideWithValue(highlights),
      closeFriendsServiceProvider.overrideWithValue(friends),
      peopleServiceProvider.overrideWithValue(_People()),
    ], child: MaterialApp(home: screen)));
    await step(tester);
    addTearDown(() => tester.pumpWidget(const SizedBox()));
  }

  Widget row({required bool mine}) => Scaffold(
      body: HighlightsRow(
          person: UserProfile(id: mine ? _me : 'friend', username: 'owner'),
          mine: mine));

  testWidgets('a new highlight needs a name and a story, then is on the row',
      (tester) async {
    await show(tester, row(mine: true));
    await tap(tester, key('highlight-new'));
    await tap(tester, find.text('Хадгалах'));
    expect(find.text('Highlight-даа нэр өгөөрэй.'), findsOneWidget);
    await tester.enterText(key('highlight-title'), 'Зун');
    await tap(tester, find.text('Хадгалах'));
    expect(find.text('Ядаж нэг story сонгоорой.'), findsOneWidget);
    await tap(tester, key('highlight-story-two'));
    await tap(tester, key('highlight-story-three'));
    await tap(tester, key('highlight-story-three')); // not this one after all

    // The server does not take a link or a rude word as a name.
    highlights.refuse =
        const PostgrestException(message: 'not allowed', code: '23514');
    await tap(tester, find.text('Хадгалах'));
    expect(
        find.textContaining('Энэ нэрийг хэрэглэх боломжгүй'), findsOneWidget);
    highlights.refuse = null;
    await tap(tester, find.text('Хадгалах'));
    expect(highlights.saved, ['null Зун [two]']);
    expect(find.byType(HighlightEditScreen), findsNothing);
    expect(find.text('Зун'), findsOneWidget);
  });

  testWidgets('leaving asks before the name is lost; once saved it is kept',
      (tester) async {
    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await step(tester);
    }

    await show(tester, row(mine: true));
    final page = find.byType(HighlightEditScreen);
    await tap(tester, key('highlight-new'));
    await back();
    expect(page, findsNothing, reason: 'nothing was changed yet');

    await tap(tester, key('highlight-new'));
    await tester.enterText(key('highlight-title'), 'Зун');
    await tap(tester, key('highlight-story-two'));
    await back();
    await tap(tester, find.text('Үргэлжлүүлэх'));
    expect(page, findsOneWidget);

    // Back while it is being saved: it goes on, and closes nothing else.
    highlights.hold = Completer();
    await tester.tap(find.text('Хадгалах'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20)); // still sliding away
    expect(page, findsOneWidget);
    highlights.hold!.complete();
    await step(tester);
    expect(page, findsNothing);
    expect(key('highlight-new'), findsOneWidget);
    expect(find.text('Зун'), findsOneWidget);
  });

  testWidgets('a highlight plays with its name and day, its owner can edit it',
      (tester) async {
    highlights.kept.add(_kept('h', 'Аялал', ['one', 'two']));
    await show(tester, row(mine: true));
    await tap(tester, key('highlight-h'));
    expect(find.byType(StoryViewerScreen), findsOneWidget);
    expect(tester.widget<Text>(key('story-time')).data, 'Аялал · 2026.11.7');
    await tap(tester, find.byTooltip('Highlight засах'));
    expect(find.byType(HighlightEditScreen), findsOneWidget);
    await tap(tester, key('highlight-delete'));
    await tap(tester, key('highlight-delete-confirm'));
    expect(highlights.kept, isEmpty);
    expect(key('highlight-h'), findsNothing);
  });

  testWidgets("another person's row has no +, and is not there while empty",
      (tester) async {
    await show(tester, row(mine: false));
    expect(key('highlights'), findsNothing);
    highlights.kept.add(_kept('h', 'Аялал', ['one']));
    await tester.pumpWidget(const SizedBox());
    await show(tester, row(mine: false));
    expect(key('highlight-h'), findsOneWidget);
    expect(key('highlight-new'), findsNothing);
    await tester.longPress(key('highlight-h'));
    await step(tester);
    expect(find.byType(HighlightEditScreen), findsNothing);
  });

  testWidgets('my story goes into a highlight from its menu', (tester) async {
    highlights.kept.add(_kept('h', 'Аялал', ['two']));
    await show(
        tester,
        StoryViewerScreen(rings: [
          StoryRing(
              userId: _me,
              author: UserProfile(id: _me, username: 'owner'),
              stories: [_story('one')])
        ]));
    await tap(tester, key('story-menu'));
    await tap(tester, key('story-highlight'));
    await tap(tester, key('highlight-add-h'));
    expect(highlights.saved, ['h Аялал [two, one]']);
  });

  testWidgets("a friend's close-friends story is marked and has its own menu",
      (tester) async {
    await show(
        tester,
        StoryViewerScreen(rings: [
          StoryRing(
              userId: 'friend',
              author: UserProfile(id: 'friend', username: 'bat'),
              stories: [_story('one', owner: 'friend', close: true)])
        ]));
    expect(key('story-close-friends'), findsOneWidget);
    await tap(tester, key('story-other-menu'));
    expect(key('story-mute'), findsOneWidget);
    expect(key('story-hide-mine'), findsOneWidget);
    expect(key('story-report'), findsOneWidget);
  });

  test('a ring is green when one of its stories is for close friends', () {
    StoryRing ring(bool close) => StoryRing(
        userId: 'friend',
        author: UserProfile(id: 'friend', username: 'bat'),
        stories: [_story('one'), _story('two', close: close)]);
    expect(ring(true).closeFriends, isTrue);
    expect(ring(false).closeFriends, isFalse);
    expect(
        Story.fromJson({
          'id': 'a',
          'user_id': 'b',
          'media_url': 'c',
          'close_friends': true,
          'created_at': '2026-12-23T00:00:00Z',
          'expires_at': '2026-12-24T00:00:00Z',
        }).closeFriends,
        isTrue);
  });

  testWidgets(
      'close friends: on the list first, found by name, taken back '
      'when it was not saved', (tester) async {
    AppColors.isDarkMode = true;
    await show(tester, const CloseFriendsScreen());
    bool on(String id) =>
        tester.widget<CheckboxListTile>(key('close-friend-$id')).value!;
    expect(on('bat'), isTrue);
    expect(on('sara'), isFalse);
    await tap(tester, key('close-friend-sara'));
    expect(friends.on, ['bat', 'sara']);
    await tester.enterText(
        find.descendant(
            of: key('close-friends-search'),
            matching: find.byType(EditableText)),
        'uya');
    await step(tester);
    await tap(tester, key('close-friend-uyangaa'));
    expect(friends.on, ['bat', 'sara', 'uyangaa']);
    friends.fail = true;
    await tap(tester, key('close-friend-uyangaa'));
    expect(on('uyangaa'), isTrue);
    expect(find.textContaining('Хадгалж чадсангүй'), findsOneWidget);
  });

  testWidgets('close friends: "Болсон" closes the page once the ticks are saved',
      (tester) async {
    AppColors.isDarkMode = true;
    bool? answer;
    await show(
        tester,
        Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async => answer = await Navigator.push(
                        context,
                        MaterialPageRoute<bool>(
                            builder: (_) => const CloseFriendsScreen())),
                    child: const Text('open')))));
    await tap(tester, find.text('open'));
    final done = key('close-friends-done');
    expect(find.descendant(of: done, matching: find.text('Болсон')),
        findsOneWidget);
    // At the foot of the page, and nobody of the list under it.
    final button = tester.getRect(done);
    expect(button.height, lessThan(60));
    expect(button.bottom, inInclusiveRange(780, 844));
    expect(tester.getRect(find.byType(ListView)).bottom,
        lessThanOrEqualTo(button.top));

    // One that cannot be saved is said, and nobody leaves without knowing.
    friends
      ..hold = Completer()
      ..fail = true;
    await tap(tester, key('close-friend-sara'));
    await tap(tester, done);
    expect(find.byType(CloseFriendsScreen), findsOneWidget);
    friends.hold!.complete();
    await step(tester);
    expect(find.byType(CloseFriendsScreen), findsOneWidget);
    expect(find.textContaining('Хадгалж чадсангүй'), findsOneWidget);
    expect(answer, isNull);

    friends
      ..hold = Completer()
      ..fail = false;
    await tap(tester, key('close-friend-sara'));
    await tap(tester, done);
    expect(find.byType(CloseFriendsScreen), findsOneWidget);
    friends.hold!.complete();
    await step(tester);
    await step(tester);
    expect(find.byType(CloseFriendsScreen), findsNothing);
    expect(answer, isTrue);
    expect(friends.on, ['bat', 'sara']);
  });
}
