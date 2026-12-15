import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/events/providers/event_provider.dart';
import 'package:night_owl_ub/features/feed/providers/comment_provider.dart';
import 'package:night_owl_ub/features/feed/providers/saved_provider.dart';
import 'package:night_owl_ub/features/feed/providers/stories_provider.dart';
import 'package:night_owl_ub/features/feed/screens/feed_screen.dart';
import 'package:night_owl_ub/features/feed/screens/feed_viewer_screen.dart';
import 'package:night_owl_ub/features/feed/widgets/comments_sheet.dart';
import 'package:night_owl_ub/features/feed/widgets/likers_sheet.dart';
import 'package:night_owl_ub/features/notifications/providers/notification_provider.dart';
import 'package:night_owl_ub/features/profile/services/block_report_service.dart';
import 'package:night_owl_ub/models/comment.dart';
import 'package:night_owl_ub/models/post.dart';
import 'package:night_owl_ub/models/user_profile.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

UserProfile _person(String id, {bool banned = false}) => UserProfile(
    id: id, username: 'user_$id', name: 'Name $id', isBanned: banned);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final likeRequests = <Uri>[];

  setUp(() async {
    likeRequests.clear();
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    await Supabase.initialize(
        url: 'https://example.test',
        anonKey: 'test-only-key',
        debug: false,
        httpClient: MockClient((request) async {
          final path = request.url.path;
          Object rows = [];
          if (path == '/rest/v1/likes' || path == '/rest/v1/comment_likes') {
            likeRequests.add(request.url);
            rows = [
              for (final name in ['bolor', 'temuulen'])
                {
                  'user_id': name,
                  'created_at': '2026-12-15T00:00:00Z',
                  'profiles': {'id': name, 'username': name, 'full_name': null}
                },
              // A like whose profile cannot be read has nothing to show.
              {'user_id': 'gone', 'created_at': '2026-12-14T00:00:00Z'}
            ];
          } else if (path == '/rest/v1/posts') {
            rows = [
              {
                'id': 'post-1',
                'user_id': 'author',
                'caption': 'fixture caption',
                'created_at': DateTime.now().toUtc().toIso8601String(),
                'likes_count': 24,
                'comments_count': 0,
                'profiles': {'id': 'author', 'username': 'fixture_author'},
              }
            ];
          }
          return http.Response(jsonEncode(rows), 200,
              headers: {'content-type': 'application/json; charset=utf-8'},
              request: request);
        }),
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false, localStorage: EmptyLocalStorage()));
  });
  tearDown(() async => Supabase.instance.dispose());

  Future<GoRouter> pump(WidgetTester tester, Widget home,
      {List<Override> overrides = const []}) async {
    AppColors.isDarkMode = true;
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(initialLocation: '/home', routes: [
      GoRoute(path: '/home', builder: (_, __) => home),
      GoRoute(
          path: '/creator/:id',
          builder: (_, state) =>
              Scaffold(body: Text('profile ${state.pathParameters['id']}'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(null),
          blockedIdsProvider.overrideWith((_) async => {'blocked'}),
          ...overrides,
        ],
        child: MaterialApp.router(
            routerConfig: router,
            theme: ThemeData(brightness: Brightness.dark))));
    await tester.pumpAndSettle();
    return router;
  }

  Widget button(String label, void Function(BuildContext) onPressed) =>
      Scaffold(
          body: Center(
              child: Builder(
                  builder: (context) => TextButton(
                      onPressed: () => onPressed(context),
                      child: Text(label)))));

  testWidgets(
      'a long press on the like count in the feed lists who liked the post',
      (tester) async {
    await pump(tester, const FeedScreen(), overrides: [
      currentProfileProvider.overrideWith((_) async => null),
      storiesProvider.overrideWith((_) async => []),
      savedPostIdsProvider.overrideWith((_) async => {}),
      feedFollowingIdsProvider.overrideWith((_) async => {}),
      upcomingEventsProvider.overrideWith((_) async => []),
      unreadNotifCountProvider.overrideWithValue(0),
    ]);
    await tester.longPress(find.text('24'));
    await tester.pumpAndSettle();

    expect(find.text('Лайк дарсан хүмүүс'), findsOneWidget);
    expect(find.text('bolor'), findsOneWidget);
    expect(find.text('temuulen'), findsOneWidget);
    expect(likeRequests.single.queryParameters['post_id'], 'eq.post-1');
    expect(likeRequests.single.queryParameters['order'],
        startsWith('created_at.desc'));
    // The press opened the list; it did not like the post.
    expect(find.text('24'), findsOneWidget);

    await tester.tap(find.text('temuulen'));
    await tester.pumpAndSettle();
    expect(find.text('profile temuulen'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the full-screen viewer gives way to the chosen person',
      (tester) async {
    await pump(
        tester,
        button(
            'open',
            (context) =>
                Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => FeedViewerScreen(
                          posts: [
                            Post(
                                id: 'p1',
                                userId: 'u1',
                                caption: 'viewer post',
                                likesCount: 7,
                                createdAt: DateTime.utc(2026, 12, 12))
                          ],
                          initialIndex: 0,
                          onOpenPost: (_) {},
                          onOpenAuthor: (_) {},
                        )))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('7'));
    await tester.pumpAndSettle();
    expect(likeRequests.single.queryParameters['post_id'], 'eq.p1');

    // Closing the list keeps the post on screen.
    await tester.tap(find.byTooltip('Хаах').last);
    await tester.pumpAndSettle();
    expect(find.text('bolor'), findsNothing);
    expect(find.text('viewer post'), findsOneWidget);

    await tester.longPress(find.text('7'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('bolor'));
    await tester.pumpAndSettle();
    expect(find.text('profile bolor'), findsOneWidget);
    expect(find.text('viewer post'), findsNothing);
  });

  testWidgets('a comment lists its own likes', (tester) async {
    await pump(tester, button('open', (c) => showCommentsSheet(c, 'post-1')),
        overrides: [
          commentsProvider.overrideWith((_, __) => Stream.value([
                Comment(
                    id: 'c1',
                    postId: 'post-1',
                    userId: 'u1',
                    body: 'nice',
                    likesCount: 2,
                    createdAt: DateTime.utc(2026, 12, 12))
              ])),
        ]);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('2'));
    await tester.pumpAndSettle();
    expect(likeRequests.single.path, '/rest/v1/comment_likes');
    expect(likeRequests.single.queryParameters['comment_id'], 'eq.c1');

    await tester.tap(find.text('bolor'));
    await tester.pumpAndSettle();
    expect(find.text('profile bolor'), findsOneWidget);
    expect(find.text('nice'), findsNothing, reason: 'both sheets are closed');
  });

  testWidgets(
      'more people load while scrolling; blocked, banned and repeated ones '
      'are left out', (tester) async {
    final asked = <int>[];
    Future<LikersPage> loader(LikeTarget target, String id,
        {required int offset, required int limit}) async {
      asked.add(offset);
      if (offset == 0) {
        return (
          people: [
            _person('blocked'),
            _person('banned', banned: true),
            for (var i = 0; i < limit - 2; i++) _person('$i'),
          ],
          rows: limit
        );
      }
      return (people: [_person('0'), _person('last')], rows: 2);
    }

    await pump(
        tester,
        button('open',
            (c) => openLikers(c, LikeTarget.post, 'p', loader: loader)));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('user_0'), findsOneWidget);
    expect(find.text('user_blocked'), findsNothing);
    expect(find.text('user_banned'), findsNothing);
    expect(asked, [0], reason: 'the next page waits until it is needed');

    await tester.scrollUntilVisible(find.text('user_last'), 400,
        scrollable: find.byType(Scrollable).last);
    await tester.pumpAndSettle();
    expect(asked, [0, LikersSheet.pageSize]);
    await tester.scrollUntilVisible(find.text('user_0'), -400,
        scrollable: find.byType(Scrollable).last);
    expect(find.text('user_0'), findsOneWidget);
  });

  testWidgets('a first page with nobody to show goes on to the next one',
      (tester) async {
    Future<LikersPage> loader(LikeTarget target, String id,
            {required int offset, required int limit}) async =>
        offset == 0
            ? (people: [_person('blocked')], rows: limit)
            : (people: [_person('next')], rows: 1);

    await pump(
        tester,
        button('open',
            (c) => openLikers(c, LikeTarget.post, 'p', loader: loader)));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('user_next'), findsOneWidget);
  });

  testWidgets('a failed list can be retried; no likes says so', (tester) async {
    var fail = true;
    Future<LikersPage> loader(LikeTarget target, String id,
        {required int offset, required int limit}) async {
      if (fail) throw StateError('offline');
      return (people: const <UserProfile>[], rows: 0);
    }

    await pump(
        tester,
        button('open',
            (c) => openLikers(c, LikeTarget.post, 'p', loader: loader)));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Жагсаалтыг ачаалж чадсангүй'), findsOneWidget);
    fail = false;
    await tester.tap(find.text('Дахин оролдох'));
    await tester.pumpAndSettle();
    expect(find.text('Одоогоор лайк алга байна'), findsOneWidget);
  });
}
