// Comments, in the sheet over the feed and on the post page: what a failed or
// held send says and where, asking again after a failed load, and targets a
// finger can hit.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/app_icons.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feed/providers/comment_provider.dart';
import 'package:night_owl_ub/features/feed/providers/feed_provider.dart';
import 'package:night_owl_ub/features/feed/screens/post_detail_screen.dart';
import 'package:night_owl_ub/features/feed/widgets/comments_sheet.dart';
import 'package:night_owl_ub/models/comment.dart';
import 'package:night_owl_ub/models/post.dart';
import 'package:night_owl_ub/models/user_profile.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const me = '10000000-0000-0000-0000-000000000001';
const other = '10000000-0000-0000-0000-000000000002';
const longName =
    'a_very_long_username_that_goes_on_and_on_and_on_and_on_and_on';

class _FixtureFeed extends FeedNotifier {
  final Post post;
  _FixtureFeed(this.post);
  @override
  Future<void> loadFeed({bool refresh = false}) async {
    state = AsyncValue.data([post]);
  }
}

Comment _comment(String id, {String name = 'bolor', int likes = 0}) => Comment(
    id: id,
    postId: 'post-1',
    userId: other,
    body: 'body of $id',
    likesCount: likes,
    createdAt: DateTime.utc(2026, 12, 12),
    author: UserProfile(id: other, username: name));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Future<http.Response> Function(http.Request) respond;
  http.Response json(http.Request request, Object data, [int status = 200]) =>
      http.Response(jsonEncode(data), status,
          headers: {'content-type': 'application/json'}, request: request);

  setUp(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    AppColors.isDarkMode = true;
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
                'created_at': '2026-10-16T00:00:00Z'
              }
            });
          }
          return respond(request);
        }));
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-password');
  });
  tearDown(() async => Supabase.instance.dispose());

  Future<void> openSheet(WidgetTester tester,
      {required List<Override> overrides}) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
        overrides: [sessionUserIdProvider.overrideWithValue(me), ...overrides],
        child: MaterialApp(
            theme: ThemeData(brightness: Brightness.dark),
            home: Scaffold(
                body: Builder(
                    builder: (context) => TextButton(
                        onPressed: () => showCommentsSheet(context, 'post-1'),
                        child: const Text('open')))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Finder inSheet(Finder what) =>
      find.descendant(of: find.byType(CommentsSheet), matching: what);

  group('comments sheet', () {
    testWidgets('a comment held for review says so inside the sheet',
        (tester) async {
      respond = (r) async => r.method == 'POST'
          ? json(r, {'moderation_status': 'pending'}, 201)
          : json(r, []);
      await openSheet(tester, overrides: [
        commentsProvider.overrideWith((_, __) => Stream.value([_comment('c1')]))
      ]);
      await tester.enterText(
          find.byKey(const ValueKey('comment-sheet-input')), 'Nice place');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('comment-sheet-send')));
      await tester.pumpAndSettle();

      // A SnackBar would sit under the sheet, where nobody sees it.
      expect(find.byType(SnackBar), findsNothing);
      expect(
          inSheet(find.text(
              'Шалгалтад байна. Модератор баталсны дараа бусдад харагдана.')),
          findsOneWidget);

      await tester.enterText(
          find.byKey(const ValueKey('comment-sheet-input')), 'One more');
      await tester.pump();
      expect(find.byKey(const ValueKey('comment-sheet-notice')), findsNothing);
    });

    testWidgets('a failed send keeps the words and gives a readable reason',
        (tester) async {
      respond = (r) async => r.method == 'POST'
          ? json(r, {'code': 'XX000', 'message': 'internal error'}, 500)
          : json(r, []);
      await openSheet(tester, overrides: [
        commentsProvider.overrideWith((_, __) => Stream.value([_comment('c1')]))
      ]);
      await tester.enterText(
          find.byKey(const ValueKey('comment-sheet-input')), 'Nice place');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('comment-sheet-send')));
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsNothing);
      expect(inSheet(find.text('Холбогдож чадсангүй. Дахин оролдоорой.')),
          findsOneWidget);
      expect(find.textContaining('PostgrestException'), findsNothing);
      expect(find.text('Nice place'), findsOneWidget);
    });

    testWidgets('comments that did not load can be asked for again',
        (tester) async {
      var asked = 0;
      await openSheet(tester, overrides: [
        commentsProvider.overrideWith((_, __) => asked++ == 0
            ? Stream<List<Comment>>.error(StateError('offline'))
            : Stream.value([_comment('c1')]))
      ]);
      expect(find.text('Сэтгэгдэл ачаалж чадсангүй'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('comment-sheet-retry')));
      await tester.pumpAndSettle();
      expect(find.text('body of c1'), findsOneWidget);
      expect(asked, 2);
    });

    testWidgets('"Хариулах" answers a touch around the word, not only on it',
        (tester) async {
      await openSheet(tester, overrides: [
        commentsProvider.overrideWith((_, __) => Stream.value([_comment('c1')]))
      ]);
      final word = tester.getRect(find.text('Хариулах'));
      // Under the word and to its right: once a miss.
      await tester.tapAt(Offset(word.right + 20, word.bottom + 5));
      await tester.pump();
      expect(find.text('bolor-д хариулж байна'), findsOneWidget);
      expect(
          tester
              .widget<TextField>(
                  find.byKey(const ValueKey('comment-sheet-input')))
              .controller!
              .text,
          '@bolor ');
    });
  });

  group('post page', () {
    Future<void> openPost(WidgetTester tester,
        {required Override comments}) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final next = respond;
      respond = (r) async {
        if (r.url.path.endsWith('/posts')) {
          return json(r, {
            'id': 'post-1',
            'user_id': other,
            'caption': 'Caption',
            'created_at': '2026-10-16T00:00:00Z',
          });
        }
        if (r.url.path.endsWith('/profiles')) {
          return json(r, {'id': me, 'username': 'fixture_me'});
        }
        if (r.url.path.endsWith('/likes')) {
          return http.Response('null', 200,
              headers: {'content-type': 'application/json'}, request: r);
        }
        return next(r);
      };
      final container = ProviderContainer(overrides: [
        sessionUserIdProvider.overrideWithValue(me),
        feedProvider.overrideWith((ref) => _FixtureFeed(Post(
            id: 'post-1',
            userId: other,
            createdAt: DateTime.utc(2026, 10, 16)))),
        comments,
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: PostDetailScreen(postId: 'post-1'))));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'the reply banner stays on one line and its cancel is a 44 px target',
        (tester) async {
      await openPost(tester,
          comments: commentsProvider('post-1').overrideWith(
              (ref) => Stream.value([_comment('c1', name: longName)])));
      await tester.ensureVisible(find.text('Хариулах'));
      await tester.tap(find.text('Хариулах'));
      await tester.pumpAndSettle();

      final banner = find.text('@$longName-д хариулж байна');
      expect(banner, findsOneWidget);
      expect(tester.getSize(banner).height, lessThan(24),
          reason: 'one line, cut with an ellipsis');
      final cancel = find.byKey(const ValueKey('comment-cancel-reply'));
      expect(tester.getSize(cancel), const Size(44, 44));
      expect(find.bySemanticsLabel('Хариулахаа болих'), findsOneWidget);

      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(banner, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets("a second tap on a comment's heart waits for the first answer",
        (tester) async {
      final pending = Completer<void>();
      final writes = <http.Request>[];
      respond = (r) async {
        if (r.url.path.endsWith('/comment_likes')) {
          writes.add(r);
          await pending.future;
          return http.Response('', 201, request: r);
        }
        return json(r, []);
      };
      await openPost(tester,
          comments: commentsProvider('post-1')
              .overrideWith((ref) => Stream.value([_comment('c1', likes: 3)])));
      final heart = find.descendant(
          of: find.byKey(const ValueKey('comment-c1')),
          matching: find.byIcon(AppIcons.like));
      await tester.ensureVisible(heart);
      await tester.tap(heart);
      await tester.pump();
      expect(find.text('4'), findsOneWidget);

      await tester.tap(find.descendant(
          of: find.byKey(const ValueKey('comment-c1')),
          matching: find.byIcon(AppIcons.likeActive)));
      await tester.pump();
      expect(writes, hasLength(1), reason: 'one request at a time');
      expect(find.text('4'), findsOneWidget);

      pending.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('dragging the page puts the keyboard away', (tester) async {
      await openPost(tester,
          comments: commentsProvider('post-1').overrideWith((ref) =>
              Stream.value([for (var i = 0; i < 12; i++) _comment('c$i')])));
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('comments that did not load offer a retry', (tester) async {
      var asked = 0;
      await openPost(tester,
          comments: commentsProvider('post-1').overrideWith((ref) =>
              asked++ == 0
                  ? Stream<List<Comment>>.error(StateError('offline'))
                  : Stream.value([_comment('c1')])));
      final retry = find.byKey(const ValueKey('post-comments-retry'));
      expect(retry, findsOneWidget);

      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.textContaining('body of c1', findRichText: true),
          findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
