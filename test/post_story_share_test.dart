import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/constants/app_constants.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/events/providers/event_provider.dart';
import 'package:night_owl_ub/features/feed/providers/feed_provider.dart';
import 'package:night_owl_ub/features/feed/providers/saved_provider.dart';
import 'package:night_owl_ub/features/feed/providers/stories_provider.dart';
import 'package:night_owl_ub/features/feed/screens/create_story_screen.dart';
import 'package:night_owl_ub/features/feed/screens/feed_screen.dart';
import 'package:night_owl_ub/features/feed/screens/story_viewer_screen.dart';
import 'package:night_owl_ub/features/feed/services/post_story_card.dart';
import 'package:night_owl_ub/features/notifications/providers/notification_provider.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';
import 'package:night_owl_ub/models/post.dart';
import 'package:night_owl_ub/models/story.dart';
import 'package:night_owl_ub/models/user_profile.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _owner = '10000000-0000-0000-0000-000000000001';
const _postId = '20000000-0000-0000-0000-000000000002';

Post _post() => Post.fromJson({
      'id': _postId,
      'user_id': 'alpha',
      'caption': 'fixture caption alpha',
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'profiles': {'id': 'alpha', 'username': 'fixture_alpha'},
    });

class _Feed extends FeedNotifier {
  int refreshes = 0;
  Completer<void>? hold;
  @override
  Future<void> loadFeed({bool refresh = false}) async {
    if (refresh) {
      refreshes++;
      await hold?.future;
    }
    hasMore.value = false;
    if (mounted) state = AsyncValue.data([_post()]);
  }
}

class _Share extends PostStoryShare {
  final bool allowed;
  final asked = <String>[];
  _Share(this.allowed);
  @override
  Future<Uint8List?> prepare(Post post) async {
    asked.add(post.id);
    return allowed ? Uint8List.fromList([1, 2, 3]) : null;
  }
}

class _Session extends PublicationSession {
  @override
  String get ownerId => _owner;
  @override
  String get token => 'captured-token';
  @override
  bool get isCurrent => true;
  @override
  void close() {}
}

/// Records the story row; the save then fails so the composer stays open.
class _Publisher extends ContentPublicationService {
  final rows = <Map<String, dynamic>>[];
  @override
  PublicationSession captureSession() => _Session();
  @override
  Future<Uint8List> prepareStoryImage(Uint8List bytes,
          {int maxDim = 1440}) async =>
      bytes;
  @override
  Future<String> uploadStory(PublicationSession session, Uint8List bytes,
          {required String path, required String contentType}) async =>
      'https://fixture.test/$path';
  @override
  Future<String?> publish(PublicationSession session, String table,
      Map<String, dynamic> row) async {
    rows.add(jsonDecode(jsonEncode(row)) as Map<String, dynamic>);
    throw const PublicationFailure('fixture publish error');
  }
}

Future<Uint8List> _png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = const Color(0xFF3366FF));
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

Future<ui.Image> _decode(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  codec.dispose();
  return frame.image;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-only-anon-key',
      debug: false,
      httpClient: MockClient((request) async => http.Response('[]', 200,
          headers: {'content-type': 'application/json'}, request: request)),
      authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          detectSessionInUri: false,
          localStorage: EmptyLocalStorage()),
    );
  });
  tearDown(() async => Supabase.instance.dispose());

  test('a story keeps the post it shares', () {
    final json = {
      'id': 's1',
      'user_id': _owner,
      'media_url': 'https://fixture.test/s1.jpg',
    };
    expect(Story.fromJson(json).sharedPostId, isNull);
    expect(Story.fromJson({...json, 'shared_post_id': _postId}).sharedPostId,
        _postId);
  });

  testWidgets('the post is drawn as a 9:16 story picture', (tester) async {
    await tester.runAsync(() async {
      final photo = await _decode(await _png(400, 300));
      for (final media in [photo, null]) {
        final jpeg = await renderPostStoryCard(
            username: 'fixture_alpha',
            media: media,
            video: media == null,
            caption: 'A long caption that runs over two lines ' * 4);
        final out = await _decode(jpeg);
        expect([out.width, out.height], [1080, 1920]);
        expect(jpeg.sublist(0, 2), [0xFF, 0xD8]); // a JPEG
        out.dispose();
      }
      photo.dispose();
    });
  });

  testWidgets('a refused post is not drawn; a video uses its still',
      (tester) async {
    final loaded = <String>[];
    Future<ui.Image?> load(String url) async {
      loaded.add(url);
      return null;
    }

    final refused =
        PostStoryShare(canShare: (_) async => false, loadImage: load);
    expect(await refused.prepare(_post()), isNull);
    expect(loaded, isEmpty);

    const base = '${AppConstants.backendUrl}/storage/v1/object/public/posts/'
        '$_owner/${_postId}_0';
    final video = Post.fromJson({
      'id': _postId,
      'user_id': _owner,
      'media_url': '$base.mp4',
      'media_type': 'video',
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'profiles': {
        'id': _owner,
        'username': 'me',
        'avatar_url': 'https://fixture.test/a.jpg'
      },
    });
    final allowed =
        PostStoryShare(canShare: (_) async => true, loadImage: load);
    Uint8List? picture;
    await tester.runAsync(() async => picture = await allowed.prepare(video));
    expect(picture, isNotNull);
    expect(loaded, ['$base.mp4.thumb.jpg', 'https://fixture.test/a.jpg']);
  });

  group('feed', () {
    late _Feed feed;
    late _Share share;
    Object? storyExtra;

    Future<void> render(WidgetTester tester, {bool allowed = true}) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      feed = _Feed();
      share = _Share(allowed);
      storyExtra = null;
      final router = GoRouter(initialLocation: '/feed', routes: [
        GoRoute(path: '/feed', builder: (_, __) => const FeedScreen()),
        GoRoute(
            path: '/story/create',
            builder: (_, state) {
              storyExtra = state.extra;
              return const Scaffold(body: Text('story composer'));
            }),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(overrides: [
        sessionUserIdProvider.overrideWithValue(null),
        currentProfileProvider.overrideWith((_) async => null),
        storiesProvider.overrideWith((_) async => []),
        savedPostIdsProvider.overrideWith((_) async => {}),
        feedFollowingIdsProvider.overrideWith((_) async => {}),
        feedProvider.overrideWith((_) => feed),
        upcomingEventsProvider.overrideWith((_) async => []),
        unreadNotifCountProvider.overrideWithValue(0),
        postStoryShareProvider.overrideWithValue(share),
      ], child: MaterialApp.router(routerConfig: router)));
      await tester.pumpAndSettle();
    }

    testWidgets('tapping "Нийтлэл" again shows the spinner and reloads',
        (tester) async {
      await render(tester);
      final container =
          ProviderScope.containerOf(tester.element(find.byType(FeedScreen)));
      final before = feed.refreshes;
      feed.hold = Completer<void>();
      container.read(feedTabReselectProvider.notifier).state++;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);
      expect(feed.refreshes, before + 1);
      feed.hold!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    });

    Future<void> openShare(WidgetTester tester) async {
      await tester.tap(find.byIcon(Icons.send_outlined).first);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('share-to-story')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('share-to-story')));
      await tester.pumpAndSettle();
    }

    testWidgets('"Story-доо нэмэх" opens the composer with the post',
        (tester) async {
      await render(tester);
      await openShare(tester);
      expect(share.asked, [_postId]);
      expect(find.text('story composer'), findsOneWidget);
      expect(storyExtra, isA<StoryShareDraft>());
      expect((storyExtra as StoryShareDraft).postId, _postId);
    });

    testWidgets('a post that may not be shared says so and stays',
        (tester) async {
      await render(tester, allowed: false);
      await openShare(tester);
      expect(find.text('story composer'), findsNothing);
      expect(
          find.textContaining('story-д хуваалцах боломжгүй'), findsOneWidget);
    });
  });

  testWidgets('the composer saves the shared post with the story',
      (tester) async {
    late Uint8List png;
    await tester.runAsync(() async => png = await _png(108, 192));
    final publisher = _Publisher();
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            home: CreateStoryScreen(
                publicationService: publisher,
                initialImage: png,
                sharedPostId: _postId))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('story-share')));
    await tester.pumpAndSettle();
    expect(publisher.rows, hasLength(1));
    expect(publisher.rows.single['shared_post_id'], _postId);
    expect(publisher.rows.single['media_type'], 'image');
  });

  group('story viewer', () {
    Future<void> step(WidgetTester tester) async {
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> open(WidgetTester tester, {String? shared}) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await step(tester);
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final story = Story(
          id: 's1',
          userId: 'author',
          mediaUrl: 'https://fixture.test/s1.jpg',
          expiresAt: DateTime.now().add(const Duration(hours: 2)),
          createdAt: DateTime.now(),
          sharedPostId: shared);
      final router = GoRouter(routes: [
        GoRoute(
            path: '/',
            builder: (_, __) => StoryViewerScreen(rings: [
                  StoryRing(
                      userId: 'author',
                      author: UserProfile(id: 'author', username: 'night_owl'),
                      stories: [story])
                ])),
        GoRoute(
            path: '/post/:id',
            builder: (_, state) =>
                Scaffold(body: Text('post ${state.pathParameters['id']}'))),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(
          ProviderScope(child: MaterialApp.router(routerConfig: router)));
      await step(tester);
    }

    testWidgets('a shared post opens from the story', (tester) async {
      await open(tester, shared: _postId);
      expect(find.text('Нийтлэлийг харах'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('story-shared-post')));
      await step(tester);
      expect(find.text('post $_postId'), findsOneWidget);
    });

    testWidgets('an ordinary story has no post link', (tester) async {
      await open(tester);
      expect(find.byKey(const ValueKey('story-shared-post')), findsNothing);
    });
  });
}
