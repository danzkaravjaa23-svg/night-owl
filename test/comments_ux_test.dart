// Comments, in the sheet over the feed and on the post page: what a failed or
// held send says and where, asking again after a failed load, targets a
// finger can hit, deleting, reporting and answering. And who may do what with
// the post itself.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/app_icons.dart';
import 'package:night_owl_ub/core/widgets/pinch_zoom.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feed/providers/comment_provider.dart';
import 'package:night_owl_ub/features/feed/providers/feed_provider.dart';
import 'package:night_owl_ub/features/feed/screens/post_detail_screen.dart';
import 'package:night_owl_ub/features/feed/widgets/comments_sheet.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';
import 'package:night_owl_ub/features/profile/services/block_report_service.dart';
import 'package:night_owl_ub/features/profile/services/report_submission_service.dart';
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

/// Blocks without a server.
class _Blocks extends BlockMutationService {
  final targets = <String>[];
  @override
  Future<void> setBlocked(PublicationSession session, String target,
          {required bool blocked}) async =>
      targets.add(target);
}

Comment _comment(String id,
        {String name = 'bolor',
        String? ownName,
        String user = other,
        String? parent,
        String status = 'approved',
        int likes = 0,
        DateTime? at}) =>
    Comment(
        id: id,
        moderationStatus: status,
        postId: 'post-1',
        userId: user,
        parentId: parent,
        body: 'body of $id',
        likesCount: likes,
        createdAt: at ?? DateTime.utc(2026, 12, 12),
        author: UserProfile(id: user, username: name, name: ownName));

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
      {required List<Override> overrides,
      bool myPost = false,
      void Function(int by)? onCount}) async {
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
                        onPressed: () => showCommentsSheet(context, 'post-1',
                            myPost: myPost, onCount: onCount),
                        child: const Text('open')))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  /// The post as the feed holds it, with three comments counted.
  Post inFeed() => Post(
      id: 'post-1',
      userId: other,
      commentsCount: 3,
      createdAt: DateTime.utc(2026, 10, 16));
  int onCard(ProviderContainer container) =>
      container.read(feedProvider).value!.single.commentsCount;

  Finder inSheet(Finder what) =>
      find.descendant(of: find.byType(CommentsSheet), matching: what);

  test('a hidden post stays out of the feed, and can be taken back', () async {
    Map<String, dynamic> row(String id) => {
          'id': id,
          'user_id': other,
          'created_at': '2026-12-12T00:00:00Z',
        };
    respond = (r) async => r.url.path.endsWith('/get_discovery_feed')
        ? json(r, [row('a'), row('b'), row('c')])
        : json(r, []);
    final feed = FeedNotifier();
    List<String> ids() => [for (final p in feed.state.value!) p.id];
    await feed.loadFeed(refresh: true);
    final undo = feed.hide('b');
    expect(ids(), ['a', 'c']);
    await feed.loadFeed(refresh: true);
    expect(ids(), ['a', 'c']);
    undo();
    expect(ids(), ['a', 'b', 'c']);
    await feed.loadFeed(refresh: true);
    expect(ids(), ['a', 'b', 'c']);
    feed.dispose();
  });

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

    testWidgets('comments stay when only their live channel breaks',
        (tester) async {
      respond = (r) async => r.method == 'POST'
          ? json(r, {'moderation_status': 'pending'}, 201)
          : json(r, []);
      var asked = 0;
      final live = StreamController<List<Comment>>()..add([_comment('c1')]);
      addTearDown(() => unawaited(live.close()));
      await openSheet(tester, overrides: [
        commentsProvider.overrideWith((_, __) => asked++ == 0
            ? live.stream
            : Stream.value([_comment('c1'), _comment('mine', user: me)]))
      ]);
      live.addError(StateError('timed out'));
      await tester.pumpAndSettle();
      expect(find.text('Сэтгэгдэл ачаалж чадсангүй'), findsNothing);
      expect(find.text('body of c1'), findsOneWidget);

      // Nobody tells the list about the next one: it is read again.
      await tester.enterText(
          find.byKey(const ValueKey('comment-sheet-input')), 'Nice place');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('comment-sheet-send')));
      await tester.pumpAndSettle();
      expect(asked, 2);
      expect(find.text('body of mine'), findsOneWidget);
    });

    for (final some in [true, false]) {
      testWidgets(
          'large text, the keyboard and ${some ? 'an' : 'no'} earlier comment '
          'fit a small phone', (tester) async {
        await openSheet(tester, overrides: [
          commentsProvider.overrideWith(
              (_, __) => Stream.value([if (some) _comment('c1')]))
        ]);
        final input = find.byKey(const ValueKey('comment-sheet-input'));
        tester.view
          ..physicalSize = const Size(360, 640)
          ..padding = const FakeViewPadding(top: 24)
          ..viewInsets = const FakeViewPadding(bottom: 300);
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(tester.getSize(input).height, lessThan(90),
            reason: 'the hint stays on one line');
        await tester.enterText(input, 'one\ntwo\nthree\nfour\nfive');
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(tester.getRect(input).bottom, lessThanOrEqualTo(340),
            reason: 'above the keyboard');
      });
    }

    testWidgets('the author keeps one comment on top, and lets it go',
        (tester) async {
      String? pinned = 'c2';
      final saved = <Map<String, dynamic>>[];
      respond = (r) async {
        if (r.method == 'PATCH') {
          saved.add(jsonDecode(r.body) as Map<String, dynamic>);
          pinned = saved.last['pinned_comment'] as String?;
          return json(r, [
            {'id': 'post-1'}
          ]);
        }
        return r.url.path.endsWith('/posts')
            ? json(r, {'comments_off': false, 'pinned_comment': pinned})
            : json(r, []);
      };
      await openSheet(tester, myPost: true, overrides: [
        commentsProvider.overrideWith((_, __) => Stream.value([
              _comment('c1'),
              _comment('c2'),
              _comment('answer', parent: 'c2'),
            ]))
      ]);
      double top(String id) => tester
          .getTopLeft(find.textContaining('body of $id', findRichText: true))
          .dy;
      expect(find.text('Бэхэлсэн'), findsOneWidget);
      expect(top('c2'), lessThan(top('answer')));
      expect(top('answer'), lessThan(top('c1')));
      // The rest waits behind "···": pinned "c2", its answer, then "c1".
      Future<void> more(int row) async {
        await tester.tap(find.byType(CommentMore).at(row));
        await tester.pumpAndSettle();
      }

      await more(1);
      expect(find.text('Мэдээлэх'), findsOneWidget);
      expect(find.text('Бэхлэх'), findsNothing, reason: 'an answer');
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      // A long press opens the same.
      await tester
          .longPress(find.textContaining('body of c1', findRichText: true));
      await tester.pumpAndSettle();
      expect(find.text('Бэхлэх'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      await more(0);
      await tester.tap(find.text('Бэхэлснийг болих'));
      await tester.pumpAndSettle();
      expect(saved.single, {'pinned_comment': null});
      expect(find.text('Бэхэлсэн'), findsNothing);
      expect(top('c1'), lessThan(top('c2')));
    });

    testWidgets('closed comments can be read, not written', (tester) async {
      respond = (r) async => r.url.path.endsWith('/posts')
          ? json(r, {'comments_off': true, 'pinned_comment': null})
          : json(r, []);
      await openSheet(tester, overrides: [
        commentsProvider.overrideWith((_, __) => Stream.value([_comment('c1')]))
      ]);
      expect(find.textContaining('body of c1', findRichText: true),
          findsOneWidget);
      expect(find.byKey(const ValueKey('comment-sheet-input')), findsNothing);
      expect(
          find.text('Энэ постын сэтгэгдлийг хаасан байна'), findsOneWidget);
    });

    testWidgets('my comment is corrected while it is new', (tester) async {
      Map<String, dynamic>? sent;
      respond = (r) async {
        if (r.url.path.endsWith('/rpc/edit_comment')) {
          sent = jsonDecode(r.body) as Map<String, dynamic>;
          return json(r, 'approved');
        }
        return json(r, []);
      };
      await openSheet(tester, overrides: [
        commentsProvider.overrideWith((_, __) => Stream.value([
              _comment('old', user: me),
              _comment('new', user: me, at: DateTime.now()),
              _comment('theirs', at: DateTime.now()),
            ]))
      ]);
      for (final (row, offered) in const [(0, false), (2, false), (1, true)]) {
        await tester.tap(find.byType(CommentMore).at(row));
        await tester.pumpAndSettle();
        expect(find.text('Засах'), offered ? findsOneWidget : findsNothing);
        if (offered) break;
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Засах'));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('ask-words')), ' better words ');
      await tester.tap(find.text('Хадгалах'));
      await tester.pumpAndSettle();
      expect(sent, {'p_comment': 'new', 'p_body': 'better words'});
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

    testWidgets('writing and deleting here change the number on the card',
        (tester) async {
      var rows = [_comment('c1', user: me)];
      var status = 'approved';
      respond = (r) async {
        if (r.method == 'DELETE') {
          rows = [];
          return json(r, [
            {'id': 'c1'}
          ]);
        }
        return r.method == 'POST'
            ? json(r, {'moderation_status': status}, 201)
            : json(r, []);
      };
      final counted = <int>[];
      await openSheet(tester, onCount: counted.add, overrides: [
        commentsProvider.overrideWith((_, __) => Stream.value(rows)),
        feedProvider.overrideWith((ref) => _FixtureFeed(inFeed())),
      ]);
      final container = ProviderScope.containerOf(
          tester.element(find.byType(CommentsSheet)),
          listen: false);
      expect(onCard(container), 3);
      Future<void> send() async {
        await tester.enterText(
            find.byKey(const ValueKey('comment-sheet-input')), 'Nice place');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('comment-sheet-send')));
        await tester.pumpAndSettle();
      }

      await send();
      expect(onCard(container), 4);
      status = 'pending';
      await send();
      expect(onCard(container), 4, reason: 'the server counts no held one');

      await tester.tap(inSheet(find.byType(CommentMore)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Устгах'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Устгах'));
      await tester.pumpAndSettle();
      expect(find.text('body of c1'), findsNothing);
      expect(onCard(container), 3);
      expect(counted, [1, -1], reason: 'what the full screen adds up');
    });

    testWidgets('a report about a comment is answered inside the sheet',
        (tester) async {
      final reported = <Object?>[];
      await openSheet(tester, overrides: [
        commentsProvider
            .overrideWith((_, __) => Stream.value([_comment('c1')])),
        reportSubmissionServiceProvider.overrideWithValue(
            ReportSubmissionService(httpClient: MockClient((r) async {
          reported.add(jsonDecode(r.body)['p_target_id']);
          return json(r, '20000000-0000-4000-8000-000000000001');
        }))),
      ]);
      expect(tester.getSize(inSheet(find.byType(CommentMore))),
          const Size(44, 44));
      await tester.tap(inSheet(find.byType(CommentMore)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Мэдээлэх'));
      await tester.pumpAndSettle();
      final reason = find.byKey(const ValueKey('report-reason-spam'));
      await tester.ensureVisible(reason);
      await tester.tap(reason);
      await tester.pump();
      await tester.ensureVisible(find.text('Модераторт илгээх'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Модераторт илгээх'));
      await tester.pumpAndSettle();
      expect(reported, ['c1']);
      expect(inSheet(find.text('Мэдээлэл хүлээн авлаа. Модератор шалгана.')),
          findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'somebody without a username goes by their own name, which opens them',
        (tester) async {
      final router = GoRouter(routes: [
        GoRoute(
            path: '/',
            builder: (context, _) => Scaffold(
                body: TextButton(
                    onPressed: () => showCommentsSheet(context, 'post-1'),
                    child: const Text('open')))),
        GoRoute(
            path: '/creator/:id',
            builder: (_, state) =>
                Scaffold(body: Text('profile ${state.pathParameters['id']}'))),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
          overrides: [
            sessionUserIdProvider.overrideWithValue(me),
            commentsProvider.overrideWith((_, __) => Stream.value(
                [_comment('c1', name: 'sr6rbkd4yk', ownName: 'Bold')])),
          ],
          child: MaterialApp.router(
              theme: ThemeData(brightness: Brightness.dark),
              routerConfig: router)));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.textContaining('sr6rbkd4yk'), findsNothing);
      await tester.tap(find.textContaining('Bold  '));
      await tester.pumpAndSettle();
      expect(find.text('profile $other'), findsOneWidget);
      expect(find.byType(CommentsSheet), findsNothing);
    });
  });

  group('post page', () {
    Future<ProviderContainer> openPost(WidgetTester tester,
        {required Override comments,
        String? viewer = me,
        Object post = const {
          'id': 'post-1',
          'user_id': other,
          'caption': 'Caption',
          'created_at': '2026-10-16T00:00:00Z',
        },
        List<Override> overrides = const []}) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final next = respond;
      respond = (r) async {
        if (r.url.path.endsWith('/posts')) return json(r, post);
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
        sessionUserIdProvider.overrideWithValue(viewer),
        feedProvider.overrideWith((ref) => _FixtureFeed(inFeed())),
        comments,
        ...overrides,
      ]);
      addTearDown(container.dispose);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
              navigatorKey: navigator,
              home: const Scaffold(body: Text('feed')))));
      navigator.currentState!.push(MaterialPageRoute<void>(
          builder: (_) => const PostDetailScreen(postId: 'post-1')));
      await tester.pumpAndSettle();
      return container;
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

    testWidgets('a tap on the photo, cut on the page, shows all of it',
        (tester) async {
      for (final photos in [
        {'media_url': 'https://example.test/a.jpg'},
        {
          'media_urls': [
            'https://example.test/a.jpg',
            'https://example.test/b.jpg'
          ]
        }
      ]) {
        await openPost(tester, post: {
          'id': 'post-1',
          'user_id': other,
          'created_at': '2026-10-16T00:00:00Z',
          ...photos
        }, comments: commentsProvider('post-1')
            .overrideWith((ref) => Stream.value([])));
        await tester.tap(find.byType(PinchZoom));
        await tester.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsOneWidget);
        expect(SystemChrome.latestStyle?.statusBarIconBrightness,
            Brightness.light,
            reason: 'the clock is read on black');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsNothing);
        expect(find.byType(PostDetailScreen), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }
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

    testWidgets('a deleted comment leaves the page and the number in the feed',
        (tester) async {
      var rows = [
        _comment('c1', user: me),
        _comment('r1', parent: 'c1'),
        _comment('held', parent: 'c1', status: 'pending'),
        _comment('c2'),
      ];
      respond = (r) async {
        if (r.method == 'DELETE') {
          rows = [rows.last];
          return json(r, [
            {'id': 'c1'}
          ]);
        }
        return json(r, []);
      };
      final container = await openPost(tester,
          comments: commentsProvider('post-1')
              .overrideWith((ref) => Stream.value(rows)));
      final more = find.byType(CommentMore).first;
      await tester.ensureVisible(more);
      await tester.tap(more);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Устгах'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Устгах'));
      await tester.pumpAndSettle();

      expect(find.textContaining('body of c1', findRichText: true),
          findsNothing);
      expect(find.textContaining('body of c2', findRichText: true),
          findsOneWidget);
      // Its answer went with it; the held one was never counted.
      expect(onCard(container), 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an answer begins with the name and keeps the words typed',
        (tester) async {
      await openPost(tester,
          comments: commentsProvider('post-1').overrideWith((ref) =>
              Stream.value([_comment('c1'), _comment('c2', name: 'sara')])));
      String typed() => tester
          .widget<TextField>(find.byType(TextField))
          .controller!
          .text;
      Future<void> answer(String id) async {
        final word = find.descendant(
            of: find.byKey(ValueKey('comment-$id')),
            matching: find.text('Хариулах'));
        await tester.ensureVisible(word);
        await tester.tap(word);
        await tester.pumpAndSettle();
      }

      await tester.enterText(find.byType(TextField), 'so true');
      await answer('c1');
      expect(typed(), '@bolor so true');
      await answer('c2');
      expect(typed(), '@sara so true');
      await tester.tap(find.byKey(const ValueKey('comment-cancel-reply')));
      await tester.pumpAndSettle();
      expect(typed(), 'so true');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets("another person's post can be reported and its author blocked",
        (tester) async {
      final blocks = _Blocks();
      final container = await openPost(tester,
          comments: commentsProvider('post-1')
              .overrideWith((ref) => Stream.value([])),
          overrides: [blockMutationServiceProvider.overrideWithValue(blocks)]);
      await tester.tap(find.byTooltip('Постын үйлдлүүд'));
      await tester.pumpAndSettle();
      expect(find.text('Постыг мэдээлэх'), findsOneWidget);
      expect(find.text('Постыг устгах'), findsNothing);

      await tester.tap(find.text('@user-г блоклох'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Блоклох'));
      await tester.pumpAndSettle();
      expect(blocks.targets, [other]);
      expect(container.read(feedProvider).value, isEmpty);
      expect(find.byType(PostDetailScreen), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('without an account a post that is gone says so',
        (tester) async {
      await openPost(tester,
          viewer: null,
          post: const [],
          comments: commentsProvider('post-1')
              .overrideWith((ref) => Stream.value([])));
      expect(tester.takeException(), isNull);
      expect(find.text('Пост олдсонгүй'), findsOneWidget);
      expect(find.text('Нэвтэрч оролцох'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
