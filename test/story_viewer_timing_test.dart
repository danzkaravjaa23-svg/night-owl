import 'dart:async';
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
import 'package:night_owl_ub/core/services/media_access.dart';
import 'package:night_owl_ub/core/widgets/authorized_media.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feed/screens/story_viewer_screen.dart';
import 'package:night_owl_ub/features/feed/widgets/story_sticker.dart';
import 'package:night_owl_ub/models/story.dart';
import 'package:night_owl_ub/models/user_profile.dart';

// MO-01 / MO-06: the owner's phone runs with every system animation scale at
// 0, so Flutter reports disableAnimations = true. The story timer must still
// measure real time, and a single tap must act at once (no double-tap wait).

const _author = 'fixture-author';
const _viewer = 'fixture-viewer';

Story _story(String id, String caption, {Object? poll}) => Story(
      id: id,
      userId: _author,
      // A protected Storage URL keeps the image offline: the signing request
      // goes to the mock client below, fails, and the viewer shows its error
      // tile instead of starting a network image download.
      mediaUrl:
          '${AppConstants.backendUrl}/storage/v1/object/public/stories/$_author/$id.jpg',
      caption: caption,
      poll: poll,
      duration: 5,
      expiresAt: DateTime.now().add(const Duration(hours: 12)),
      createdAt: DateTime.now().subtract(const Duration(minutes: 5)),
    );

StoryRing _ring(List<Story> stories) => StoryRing(
      userId: _author,
      author: UserProfile(id: _author, username: 'fixture_author'),
      stories: stories,
    );

StoryRing _person(String id, String name, {Set<String> seen = const {}}) =>
    StoryRing(
        userId: id,
        author: UserProfile(id: id, username: name),
        stories: [
          _story('$id-1', 'first of $name'),
          _story('$id-2', 'second of $name'),
          _story('$id-3', 'third of $name'),
        ],
        seenIds: seen);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<http.Request> likeWrites;
  // When set, a like's answer waits for it.
  Completer<void>? likeGate;
  late List<http.Request> replies;
  late List<Object?> votes; // what the poll was asked with
  // When set, a story reply's answer waits for it; else it is refused.
  Completer<void>? replyGate;

  setUp(() async {
    likeWrites = [];
    likeGate = null;
    replies = [];
    votes = [];
    replyGate = null;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-only-anon-key',
      debug: false,
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path == '/auth/v1/token') {
          final payload = base64Url
              .encode(utf8.encode(jsonEncode({
                'sub': _viewer,
                'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
              })))
              .replaceAll('=', '');
          return http.Response(
              jsonEncode({
                'access_token': 'fixture.$payload.fixture',
                'refresh_token': 'fixture-refresh',
                'token_type': 'bearer',
                'expires_in': 3600,
                'user': {
                  'id': _viewer,
                  'aud': 'authenticated',
                  'created_at': '2026-11-01T00:00:00Z'
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
              request: request);
        }
        if (path == '/rest/v1/story_likes') {
          if (request.method == 'POST' || request.method == 'DELETE') {
            likeWrites.add(request);
            await likeGate?.future;
            return http.Response('', 201, request: request);
          }
          return http.Response('[]', 200,
              headers: {'content-type': 'application/json'}, request: request);
        }
        if (path == '/rest/v1/rpc/story_poll') {
          final choice = (jsonDecode(request.body) as Map)['p_choice'];
          votes.add(choice);
          return http.Response(
              jsonEncode({
                'mine': choice,
                'counts': choice == null ? null : [1, 3]
              }),
              200,
              headers: {'content-type': 'application/json'},
              request: request);
        }
        if (path == '/rest/v1/rpc/send_direct_message') {
          replies.add(request);
          await replyGate?.future;
        }
        return http.Response(
            '{"statusCode":"400","error":"fixture","message":"offline fixture"}',
            400,
            headers: {'content-type': 'application/json'},
            request: request);
      }),
      authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          detectSessionInUri: false,
          localStorage: EmptyLocalStorage()),
    );
    // The viewer toggles immersive mode on open/close.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            SystemChannels.platform, (call) async => null);
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    await Supabase.instance.dispose();
  });

  void disableAnimations(WidgetTester tester) {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }

  final viewer = find.byType(StoryViewerScreen);

  double progress(WidgetTester tester) => tester
      .widget<FractionallySizedBox>(find.descendant(
          of: viewer, matching: find.byType(FractionallySizedBox)))
      .widthFactor!;

  // The signing of the picture fails, so the second frame shows its error
  // tile, which starts the story's time, and the third is the first tick
  // (elapsed 0). No fake time passes in any of them.
  Future<void> started(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
  }

  // Opens the viewer as a pushed route (as the app does), so the viewer can
  // close itself after the last story without emptying the navigator.
  Future<void> open(WidgetTester tester, StoryRing ring,
      [StoryRing? next]) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(ProviderScope(
      overrides: [sessionUserIdProvider.overrideWith((ref) => null)],
      child: MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: Text('fixture-home')),
      ),
    ));
    nav.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => StoryViewerScreen(
            rings: [ring, if (next != null) next])));
    await started(tester);
    expect(viewer, findsOneWidget);
  }

  Future<void> pull(WidgetTester tester, double dx) async {
    await tester.timedDragFrom(tester.getCenter(viewer), Offset(dx, 0),
        const Duration(milliseconds: 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets(
      'with system animations off a 5 s story still lasts 5 s before closing',
      (tester) async {
    disableAnimations(tester);
    await open(tester, _ring([_story('only', 'Ганц түүх')]));

    // Before the fix Flutter scaled the timer to 5% (0.25 s): the story
    // was already finished and the viewer closed at this point.
    await tester.pump(const Duration(seconds: 1));
    expect(viewer, findsOneWidget);
    expect(progress(tester), closeTo(0.2, 0.02));

    await tester.pump(const Duration(seconds: 3));
    expect(viewer, findsOneWidget);
    expect(progress(tester), closeTo(0.8, 0.02));

    await tester.pump(const Duration(milliseconds: 900));
    expect(viewer, findsOneWidget, reason: '4.9 s: still showing the story');
    expect(progress(tester), closeTo(0.98, 0.02));

    // Past 5 s the only story completes and the viewer closes itself.
    await tester.pump(const Duration(milliseconds: 200));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(viewer, findsNothing);
    expect(find.text('fixture-home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the bars of the phone come back on every Android',
      (tester) async {
    final asked = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (call) async {
      if (call.method.startsWith('SystemChrome.setEnabled')) {
        asked.add('${call.method.split('.').last} ${call.arguments}');
      }
      return null;
    });
    await open(tester, _ring([_story('only', 'Ганц түүх')]));
    expect(asked, ['setEnabledSystemUIMode SystemUiMode.immersive']);
    asked.clear();
    await tester.pumpWidget(const SizedBox());
    expect(asked, [
      // All that Android 7 to 9 understand.
      'setEnabledSystemUIOverlays [SystemUiOverlay.top, SystemUiOverlay.bottom]',
      'setEnabledSystemUIMode SystemUiMode.edgeToEdge'
    ]);
  });

  testWidgets('a poll is answered once, on the story, and shows the others',
      (tester) async {
    await open(
        tester,
        _ring([
          _story('asked', 'words', poll: {
            'q': 'Өнөөдөр гарах уу?',
            'o': ['Тийм', 'Үгүй'],
            'x': .5,
            'y': .5,
            's': 1,
            'a': 0
          }),
          _story('next', 'second'),
        ]));
    expect(find.text('Өнөөдөр гарах уу?'), findsOneWidget);
    expect(find.textContaining('%'), findsNothing);
    // On the right side, where a tap elsewhere goes to the next story.
    await tester.tap(find.byKey(const ValueKey('story-poll-1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(votes, [null, 1]);
    expect(find.text('25%'), findsOneWidget);
    expect(find.text('75%'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('story-poll-0')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(votes, hasLength(2));
    expect(find.text('Өнөөдөр гарах уу?'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a video that cannot be shown does not hold up the stories',
      (tester) async {
    disableAnimations(tester);
    final video = Story(
        id: 'clip',
        userId: _author,
        mediaUrl:
            '${AppConstants.backendUrl}/storage/v1/object/public/stories/$_author/clip.mp4',
        mediaType: 'video',
        duration: 5,
        expiresAt: DateTime.now().add(const Duration(hours: 12)),
        createdAt: DateTime.now());
    await tester.pumpWidget(ProviderScope(
        overrides: [sessionUserIdProvider.overrideWith((ref) => null)],
        child: MaterialApp(home: StoryViewerScreen(rings: [_ring([video])]))));
    await started(tester);
    expect(find.text('Видео ачаалж чадсангүй'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(progress(tester), closeTo(0.2, 0.02));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the time of a story starts when its picture is there',
      (tester) async {
    disableAnimations(tester);
    final signed = Completer<String>();
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWith((ref) => null),
          authorizedMediaSignerProvider
              .overrideWithValue((_) => signed.future),
        ],
        child: MaterialApp(
            home: StoryViewerScreen(rings: [_ring([_story('one', 'Нэг')])]))));
    // Longer than the story takes.
    await tester.pump(const Duration(seconds: 8));
    expect(progress(tester), 0);
    signed.completeError(StateError('offline'));
    await started(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(progress(tester), closeTo(0.2, 0.02));

    // The app is left for longer than the rest of the story.
    void go(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);
    const away = [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused
    ];
    const back = [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed
    ];
    go(away);
    await tester.pump(const Duration(seconds: 20));
    go(back);
    await tester.pump();
    expect(progress(tester), closeTo(0.2, 0.02));
    await tester.pump(const Duration(seconds: 1));
    expect(progress(tester), closeTo(0.4, 0.02));

    // One that was held stays held.
    await tester.tapAt(tester.getCenter(viewer));
    await tester.pump();
    final held = progress(tester);
    go(away);
    go(back);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(progress(tester), held);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a photo keeps the 9:16 frame it had in the editor',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, _ring([_story('one', 'Нэг')]));
    final frame = tester.getSize(find.byType(AuthorizedImage));
    expect(frame.width, 390);
    expect(frame.height, closeTo(390 * 16 / 9, 0.1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a person starts at their first new story', (tester) async {
    await open(
        tester,
        _person('p1', 'anna', seen: {'p1-1', 'p1-2'}),
        _person('p2', 'bold', seen: {'p2-1', 'p2-2', 'p2-3'}));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('third of anna'), findsOneWidget);
    // Everything of the next one was seen: from the beginning.
    await pull(tester, -250);
    expect(find.text('first of bold'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'a tap on the picture only closes the keyboard, and what was typed for '
      'one person is not there for the next', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, _person('p1', 'anna'), _person('p2', 'bold'));
    final field = find.byType(TextField);
    String typed() => tester.widget<TextField>(field).controller!.text;
    await tester.enterText(field, 'сайн уу');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    // Right above the keyboard.
    expect(tester.getRect(field).bottom, closeTo(844 - 300 - 8, 6));
    expect(tester.testTextInput.isVisible, isTrue);

    // At the side, where a tap goes to the next story.
    await tester.tapAt(const Offset(370, 300));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.text('first of anna'), findsOneWidget);
    expect(typed(), 'сайн уу');
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();

    await pull(tester, -250);
    expect(find.text('first of bold'), findsOneWidget);
    expect(typed(), isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the name opens the profile and the story waits meanwhile',
      (tester) async {
    disableAnimations(tester);
    final router = GoRouter(routes: [
      GoRoute(
          path: '/',
          builder: (_, __) =>
              StoryViewerScreen(rings: [_ring([_story('one', 'Нэг')])])),
      GoRoute(
          path: '/creator/:id',
          builder: (_, state) => Scaffold(
              appBar: AppBar(),
              body: Text('profile-${state.pathParameters['id']}'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
        overrides: [sessionUserIdProvider.overrideWith((ref) => null)],
        child: MaterialApp.router(routerConfig: router)));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final before = progress(tester);
    await tester.tap(find.byKey(const ValueKey('story-author')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('profile-${_story('one', '').userId}'), findsOneWidget);
    await tester.pump(const Duration(seconds: 20));
    router.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(viewer, findsOneWidget);
    expect(progress(tester), closeTo(before, 0.2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a two-finger pinch keeps the story and its progress still',
      (tester) async {
    disableAnimations(tester);
    await open(
        tester,
        _ring([
          _story('first', 'Эхний түүх'),
          _story('second', 'Дараагийн түүх'),
        ]));
    await tester.pump(const Duration(seconds: 1));
    final before = progress(tester);
    final picture = find.byType(AuthorizedImage);
    final rest = tester.getRect(picture);
    final first = await tester.startGesture(rest.center - const Offset(40, 0),
        pointer: 1);
    final second = await tester.startGesture(rest.center + const Offset(40, 0),
        pointer: 2);
    await first.moveBy(const Offset(-40, 0));
    await second.moveBy(const Offset(40, 0));
    await tester.pump();
    // Twice the span between the fingers: twice the size.
    expect(tester.getRect(picture).width, closeTo(rest.width * 2, 1));

    // Longer than the story: it neither runs out nor moves on.
    await tester.pump(const Duration(seconds: 6));
    expect(progress(tester), before);
    expect(find.text('Эхний түүх'), findsOneWidget);

    await first.up();
    await second.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getRect(picture), rest);
    await tester.pump(const Duration(seconds: 1));
    expect(progress(tester), closeTo(before + 0.2, 0.03));
    expect(find.text('Эхний түүх'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a story that ends under another page closes only itself',
      (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(ProviderScope(
        overrides: [sessionUserIdProvider.overrideWith((ref) => null)],
        child: MaterialApp(
            navigatorKey: nav,
            home: const Scaffold(body: Text('fixture-home')))));
    nav.currentState!.push(MaterialPageRoute<void>(
        builder: (_) =>
            StoryViewerScreen(rings: [_ring([_story('only', 'Ганц')])])));
    await started(tester);
    // Leaves the story running under it.
    nav.currentState!.push(PageRouteBuilder<void>(
        opaque: false, pageBuilder: (_, __, ___) => const Text('over')));
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(seconds: 1));
    expect(viewer, findsNothing);
    expect(find.text('over'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('single taps on a story act immediately (no double-tap wait)',
      (tester) async {
    disableAnimations(tester);
    await open(
        tester,
        _ring([
          _story('first', 'Эхний түүх'),
          _story('second', 'Дараагийн түүх'),
        ]));
    await tester.pump(const Duration(milliseconds: 100));

    // The full-screen story detector (tap zones + swipe-down to close) must
    // not listen for double taps: that makes Flutter hold every single tap
    // for ~300 ms.
    final storyDetector = tester
        .widgetList<GestureDetector>(
            find.descendant(of: viewer, matching: find.byType(GestureDetector)))
        .where((d) => d.onTapUp != null && d.onVerticalDragEnd != null)
        .single;
    expect(storyDetector.onDoubleTap, isNull);

    final box = tester.getRect(viewer);
    Offset at(double fx) =>
        Offset(box.left + box.width * fx, box.top + box.height * 0.45);
    expect(find.text('Эхний түүх'), findsOneWidget);

    // Right side → next story, within the same frame (no fake time passes).
    await tester.tapAt(at(0.85));
    await tester.pump();
    expect(find.text('Дараагийн түүх'), findsOneWidget);
    expect(find.text('Эхний түүх'), findsNothing);

    // Centre → pause immediately; the bar does not move while paused.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tapAt(at(0.5));
    await tester.pump();
    final paused = progress(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(progress(tester), paused);
    expect(find.text('Дараагийн түүх'), findsOneWidget);

    // Centre again → resume; real time drives the bar (1 s = 20% of 5 s).
    await tester.tapAt(at(0.5));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(progress(tester), closeTo(paused + 0.2, 0.03));

    // Left side → previous story, immediately.
    await tester.tapAt(at(0.15));
    await tester.pump();
    expect(find.text('Эхний түүх'), findsOneWidget);
    expect(find.text('Дараагийн түүх'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('the heart button likes the story without moving to the next',
      (tester) async {
    await tester.runAsync(() => Supabase.instance.client.auth
        .signInWithPassword(
            email: 'viewer@example.test', password: 'fixture-password'));
    disableAnimations(tester);
    await open(
        tester,
        _ring([
          _story('first', 'Эхний түүх'),
          _story('second', 'Дараагийн түүх'),
        ]));
    await tester.pump(const Duration(milliseconds: 100));

    final semantics = tester.ensureSemantics();
    bool? toggled(WidgetTester tester, Finder finder) => tester
        .getSemantics(finder)
        .getSemanticsData()
        .flagsCollection
        .isToggled
        .toBoolOrNull();
    final heart = find.bySemanticsLabel('Таалагдах');
    expect(heart, findsOneWidget);
    expect(toggled(tester, heart), isFalse);

    await tester.tap(heart);
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }

    expect(likeWrites, hasLength(1));
    expect(likeWrites.single.method, 'POST');
    expect(
        jsonDecode(likeWrites.single.body), containsPair('story_id', 'first'));
    expect(toggled(tester, heart), isTrue);
    // Liking is not a navigation tap: the same story stays on screen.
    expect(find.text('Эхний түүх'), findsOneWidget);
    expect(find.text('Дараагийн түүх'), findsNothing);
    expect(tester.takeException(), isNull);
    semantics.dispose();

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a second tap on the heart waits for the first answer',
      (tester) async {
    await tester.runAsync(() => Supabase.instance.client.auth
        .signInWithPassword(
            email: 'viewer@example.test', password: 'fixture-password'));
    disableAnimations(tester);
    await open(tester, _ring([_story('first', 'Эхний түүх')]));
    await tester.pump(const Duration(milliseconds: 100));
    final heart = find.bySemanticsLabel('Таалагдах');

    likeGate = Completer<void>();
    await tester.tap(heart);
    await tester.pump();
    await tester.tap(heart);
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
    // Not a like and its undo racing each other.
    expect(likeWrites, hasLength(1));
    expect(likeWrites.single.method, 'POST');

    likeGate!.complete();
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
    // Answered: the next tap is the undo.
    await tester.tap(heart);
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
    expect(likeWrites.map((r) => r.method), ['POST', 'DELETE']);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a refused story reply comes back, an unanswered one does not',
      (tester) async {
    await tester.runAsync(() => Supabase.instance.client.auth
        .signInWithPassword(
            email: 'viewer@example.test', password: 'fixture-password'));
    await open(tester, _ring([_story('first', 'Эхний түүх')]));
    final field = find.byType(TextField);
    String draft() => tester.widget<TextField>(field).controller!.text;
    // While the push runs, the home route below shows each snackbar too.
    Finder toast(Finder text) => find.descendant(of: viewer, matching: text);
    Future<void> reply(String text) async {
      await tester.enterText(field, text);
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
    }

    // Refused: it surely did not arrive, so the words come back.
    await reply('татгалзав');
    await tester.pump();
    expect(draft(), 'татгалзав');
    expect(toast(find.text('Илгээж чадсангүй')), findsOneWidget);
    ScaffoldMessenger.of(tester.element(field)).removeCurrentSnackBar();

    // No answer in 15 s: it may have arrived, and once the story goes on
    // the field faces the next one.
    replyGate = Completer<void>();
    await reply('хариугүй');
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    expect(replies, hasLength(2));
    expect(draft(), isEmpty);
    expect(toast(find.textContaining('Илгээсэн эсэхийг баталж чадсангүй.')),
        findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
  testWidgets('a pull to the side goes straight to the next or previous person',
      (tester) async {
    await open(tester, _person('p1', 'anna'), _person('p2', 'bold'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('first of anna'), findsOneWidget);

    // A short pull changes nothing; the story goes on.
    await pull(tester, -40);
    expect(find.text('first of anna'), findsOneWidget);
    await pull(tester, -250);
    expect(find.text('first of bold'), findsOneWidget);
    await pull(tester, 250);
    expect(find.text('first of anna'), findsOneWidget);
    // Past the last person the viewer closes.
    await pull(tester, -250);
    await pull(tester, -250);
    await tester.pump(const Duration(milliseconds: 500));
    expect(viewer, findsNothing);
    expect(find.text('fixture-home'), findsOneWidget);
  });

  test('words and a sticker share the caption of a video story', () {
    final sticker = kOwlStickers.first;
    final both = joinStoryCaption('Сайн уу\nнайзууд ', sticker);
    expect(
        splitStoryCaption(both), (words: 'Сайн уу\nнайзууд', sticker: sticker));
    expect(splitStoryCaption(sticker), (words: '', sticker: sticker));
    expect(
        splitStoryCaption('just words'), (words: 'just words', sticker: null));
    expect(splitStoryCaption(null), (words: '', sticker: null));
    expect(joinStoryCaption('  ', null), '');
  });

  test('a username nobody chose gives way to the person\'s own name', () {
    expect(UserProfile.nameToShow('sr6rbkd4yk', 'Natse'), 'Natse');
    expect(UserProfile.nameToShow('sr6rbkd4yk', null), 'sr6rbkd4yk');
    expect(UserProfile.nameToShow('@uyangaa', 'Uyngaa G'), 'uyangaa');
    for (final chosen in ['batbold123', 'uyangaa', 'yumi_24', 'sugarlounge']) {
      expect(UserProfile.isPlaceholderUsername(chosen), isFalse,
          reason: chosen);
    }
    expect(UserProfile.labelOf(null), 'Хэрэглэгч');
  });
}
