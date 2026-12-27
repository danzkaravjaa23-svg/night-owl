import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:video_player/video_player.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:night_owl_ub/core/widgets/authorized_media.dart';
import 'package:night_owl_ub/core/widgets/video_view_io.dart' as native;
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/events/providers/event_provider.dart';
import 'package:night_owl_ub/features/feed/providers/reels_provider.dart';
import 'package:night_owl_ub/features/feed/providers/saved_provider.dart';
import 'package:night_owl_ub/features/feed/providers/stories_provider.dart';
import 'package:night_owl_ub/features/feed/screens/feed_screen.dart';
import 'package:night_owl_ub/features/feed/screens/feed_viewer_screen.dart';
import 'package:night_owl_ub/features/feed/screens/post_detail_screen.dart';
import 'package:night_owl_ub/features/feed/screens/reels_screen.dart';
import 'package:night_owl_ub/features/feed/widgets/story_video.dart';
import 'package:night_owl_ub/models/post.dart';

/// Every video is as large as its address says: ".../1080x1350.mp4".
class _Player extends VideoPlayerPlatform {
  final _events = <int, StreamController<VideoEvent>>{};

  /// The videos wait for this before they can be shown.
  Completer<void>? held;
  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async {
    final id = _events.length + 1;
    final size = RegExp(r'(\d+)x(\d+)').firstMatch(dataSource.uri!)!;
    final events = _events[id] = StreamController<VideoEvent>();
    final ready = VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 15),
        size: Size(double.parse(size[1]!), double.parse(size[2]!)));
    held == null
        ? events.add(ready)
        : unawaited(held!.future.then((_) => events.add(ready)));
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId]!.stream;
  @override
  Future<void> dispose(int playerId) async => _events[playerId]!.close();
  @override
  Future<void> play(int playerId) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {}
  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;
  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const SizedBox.expand();
}

/// The owner's rule: a video is never cut. What was posted square stays
/// square, and a 9:16 one fills the short videos exactly.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const shapes = {
    'square': Size(1080, 1080),
    '4:5': Size(1080, 1350),
    '9:16': Size(1080, 1920),
    'wide': Size(1920, 1080),
  };
  // The screen, and how much of its bottom the dock takes.
  const phones = {
    'Galaxy S24 Ultra': (Size(384, 832), 108.0),
    'iPhone 16': (Size(393, 852), 118.0),
    'a short phone with three buttons': (Size(360, 640), 132.0),
  };
  String url(Size size) =>
      'https://media.test/${size.width.toInt()}x${size.height.toInt()}.mp4';
  late List<Map<String, dynamic>> posts;
  late _Player player;

  setUp(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    VideoPlayerPlatform.instance = player = _Player();
    native.videoFileCache = null;
    photoShapes.clear();
    SharedPreferences.setMockInitialValues({});
    posts = [];
    await Supabase.initialize(
        url: 'https://example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false, localStorage: EmptyLocalStorage()),
        httpClient: MockClient((request) async => http.Response(
            jsonEncode(request.url.path.endsWith('/posts') ? posts : []), 200,
            headers: {'content-type': 'application/json'}, request: request)));
  });
  tearDown(() async => Supabase.instance.dispose());

  Future<void> show(WidgetTester tester, Widget page, Size screen,
      {double dock = 0, List<Override> overrides = const []}) async {
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    final router =
        GoRouter(routes: [GoRoute(path: '/', builder: (_, __) => page)]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(null),
          currentProfileProvider.overrideWith((_) async => null),
          storiesProvider.overrideWith((_) async => []),
          savedPostIdsProvider.overrideWith((_) async => {}),
          upcomingEventsProvider.overrideWith((_) async => []),
          ...overrides,
        ],
        child: MaterialApp.router(
            routerConfig: router,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(padding: EdgeInsets.only(top: 30, bottom: dock)),
                child: child!))));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Where the whole picture lies on the screen, cut or not.
  Rect picture(WidgetTester tester) =>
      tester.getRect(find.byType(VideoPlayer).first);

  /// The room a post gives it.
  Rect frameOf(WidgetTester tester) => tester.getRect(find
      .ancestor(
          of: find.byType(VideoPlayer).first,
          matching: find.byType(AspectRatio))
      .last);
  void whole(Rect shown, Size video, Rect frame, String what) {
    expect(shown.width / shown.height,
        closeTo(video.width / video.height, .01),
        reason: '$what keeps its shape');
    expect(shown.left, greaterThanOrEqualTo(frame.left - .5), reason: what);
    expect(shown.right, lessThanOrEqualTo(frame.right + .5), reason: what);
    expect(shown.top, greaterThanOrEqualTo(frame.top - .5), reason: what);
    expect(shown.bottom, lessThanOrEqualTo(frame.bottom + .5), reason: what);
  }

  for (final MapEntry(key: phone, value: (screen, dock)) in phones.entries) {
    testWidgets('$phone: a video opened from the feed is whole',
        (tester) async {
      for (final MapEntry(key: name, value: size) in shapes.entries) {
        await show(
            tester,
            FeedViewerScreen(
                posts: [
                  Post(
                      id: 'p',
                      userId: 'u',
                      mediaUrl: url(size),
                      createdAt: DateTime.utc(2026, 12, 27))
                ],
                initialIndex: 0,
                onOpenPost: (_) {},
                onOpenAuthor: (_) {}),
            screen);
        final shown = picture(tester);
        whole(shown, size, Offset.zero & screen, '$name on $phone');
        expect(
            shown.width > screen.width - 1 || shown.height > screen.height - 1,
            isTrue,
            reason: '$name is as large as it gets');
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$phone: a short video is whole, clear of the dock',
        (tester) async {
      for (final MapEntry(key: name, value: size) in shapes.entries) {
        // Its still picture came first and told the shape.
        photoShapes[url(size)] = size.aspectRatio;
        await show(tester, const ReelsScreen(), screen, dock: dock, overrides: [
          followingReelsProvider.overrideWith((_) async => []),
          reelsProvider.overrideWith((_) async => [
                {
                  'id': 'r',
                  'user_id': 'u',
                  'media_url': url(size),
                  'media_type': 'video',
                  'profiles': {'username': 'owl'}
                }
              ]),
        ]);
        final shown = picture(tester);
        final tall = screen.width / size.aspectRatio;
        // Too tall to stand above the dock: then it goes on under it.
        final fits = tall <= screen.height - dock;
        whole(
            shown,
            size,
            Rect.fromLTRB(0, 0, screen.width,
                fits ? screen.height - dock : screen.height),
            '$name on $phone');
        expect(shown.width, closeTo(screen.width, 1),
            reason: '$name is as wide as the screen');
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('in the feed only a video taller than 4:5 is cut',
      (tester) async {
    for (final MapEntry(key: name, value: size) in shapes.entries) {
      posts = [
        {
          'id': 'post-$name',
          'user_id': 'u',
          'media_url': url(size),
          'media_type': 'video',
          'created_at': DateTime.now().toUtc().toIso8601String(),
          'profiles': {'id': 'u', 'username': 'owl'},
        }
      ];
      await show(tester, const FeedScreen(), const Size(384, 832));
      final shown = picture(tester);
      final frame = frameOf(tester);
      expect(frame.width, 384);
      if (name == '9:16') {
        expect(frame.width / frame.height, closeTo(.8, .01));
        expect(shown.width, closeTo(384, 1), reason: 'its sides are there');
      } else {
        whole(shown, size, frame, '$name in the feed');
        expect(frame.size.aspectRatio, closeTo(size.aspectRatio, .01),
            reason: 'no black around it');
      }
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the posts keep their place from the still picture on',
      (tester) async {
    player.held = Completer<void>();
    posts = [
      {
        'id': 'post',
        'user_id': 'u',
        'media_url': url(const Size(1080, 1080)),
        'media_type': 'video',
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'profiles': {'id': 'u', 'username': 'owl'},
      }
    ];
    Rect frame() => tester.getRect(find
        .ancestor(
            of: find.byType(native.VideoView),
            matching: find.byType(AspectRatio))
        .first);
    await show(tester, const FeedScreen(), const Size(384, 832));
    expect(frame().height, 480, reason: 'nothing is known yet');
    // Another page learned the shape: this card hears of it from its own
    // video, though the shape itself is no news then.
    photoShapes[url(const Size(1080, 1080))] = 1;
    player.held!.complete();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(frame().height, 384);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('on the page of a post every video is whole', (tester) async {
    for (final MapEntry(key: name, value: size) in shapes.entries) {
      posts = [
        {
          'id': 'post-$name',
          'user_id': 'u',
          'media_url': url(size),
          'media_type': 'video',
          'created_at': '2026-12-27T00:00:00Z',
          'profiles': {'id': 'u', 'username': 'owl'},
        }
      ];
      await show(tester, PostDetailScreen(postId: 'post-$name'),
          const Size(384, 832));
      final shown = picture(tester);
      whole(shown, size, frameOf(tester), '$name on its page');
      expect(frameOf(tester).size.aspectRatio,
          closeTo(size.aspectRatio.clamp(.75, 2), .01),
          reason: 'black only at the sides of a tall one');
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a story shows all of its video', (tester) async {
    for (final MapEntry(key: name, value: size) in shapes.entries) {
      const screen = Size(384, 832);
      await show(tester, Scaffold(body: StoryVideoView(url: url(size), height: 832)),
          screen);
      whole(picture(tester), size, Offset.zero & screen, '$name as a story');
    }
    await tester.pumpWidget(const SizedBox());
  });
}
