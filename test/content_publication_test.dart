import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as image;
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:night_owl_ub/core/theme/app_fonts.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feed/screens/create_reel_screen.dart';
import 'package:night_owl_ub/core/constants/stickers.dart';
import 'package:night_owl_ub/core/theme/app_icons.dart';
import 'package:night_owl_ub/core/widgets/gradient_button.dart';
import 'package:night_owl_ub/core/widgets/owl_sticker.dart';
import 'package:night_owl_ub/features/feed/screens/create_story_screen.dart';
import 'package:night_owl_ub/features/discovery/services/discovery_service.dart';
import 'package:night_owl_ub/features/map/providers/venue_story_activity_provider.dart';
import 'package:night_owl_ub/features/post/screens/create_post_screen.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';
import 'package:night_owl_ub/features/post/utils/post_media.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:night_owl_ub/core/constants/photo_filters.dart';
import 'package:night_owl_ub/core/widgets/video_filter_strip.dart';

const owner = '10000000-0000-0000-0000-000000000001';
const other = '10000000-0000-0000-0000-000000000002';
const postId = '20000000-0000-4000-8000-000000000001';

http.Response jsonResponse(Object? data, [int status = 200]) =>
    http.Response(jsonEncode(data), status,
        headers: {'content-type': 'application/json'});

class DraftSession extends PublicationSession {
  bool active = true;
  @override
  String get ownerId => owner;
  @override
  String get token => 'captured-token';
  @override
  bool get isCurrent => active;
  @override
  void close() => active = false;
}

class ComposerService extends ContentPublicationService {
  final scope = DraftSession();
  final Uint8List imageBytes;
  final rows = <Map<String, dynamic>>[];
  int uploads = 0;
  final uploadPaths = <String>[];
  final uploadContentTypes = <String>[];
  Completer<String>? pendingUpload;
  Completer<void>? pendingPublish;
  Object? failure;
  String? status = 'approved';
  ComposerService(this.imageBytes);
  @override
  PublicationSession captureSession() => scope;
  @override
  Future<Object> preparePostImage(PickedMediaFile media) async => imageBytes;
  @override
  Future<Uint8List?> preparePostThumbnail(
          PickedMediaFile media, Object blob) async =>
      null;
  @override
  Future<Uint8List> prepareStoryImage(Uint8List bytes,
          {int maxDim = 1440}) async =>
      bytes;
  final textPosts = <(String, int)>[];
  @override
  Future<Uint8List> prepareTextPost(String text, int style) async {
    textPosts.add((text, style));
    return imageBytes;
  }

  @override
  Future<Uint8List?> prepareTextThumbnail(Uint8List jpeg) async => null;
  Future<String> upload() async {
    uploads++;
    if (pendingUpload != null) return await pendingUpload!.future;
    return 'https://fixture.test/media.png';
  }

  @override
  Future<String> uploadPost(PublicationSession session, Object blob,
      {required String path,
      required String contentType,
      void Function(double)? onProgress}) {
    uploadPaths.add(path);
    uploadContentTypes.add(contentType);
    return upload();
  }

  @override
  Future<String> uploadStory(PublicationSession session, Uint8List bytes,
          {required String path, required String contentType}) =>
      upload();
  @override
  Future<String?> publish(PublicationSession session, String table,
      Map<String, dynamic> row) async {
    rows.add(jsonDecode(jsonEncode(row)) as Map<String, dynamic>);
    await pendingPublish?.future;
    if (failure != null) throw failure!;
    return status;
  }
}

class _ComposerVideoPlatform extends VideoPlayerPlatform {
  final _streams = <int, StreamController<VideoEvent>>{};
  int _nextId = 0;

  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async {
    final id = ++_nextId;
    _streams[id] = StreamController<VideoEvent>()
      ..add(VideoEvent(
          eventType: VideoEventType.initialized,
          duration: const Duration(seconds: 15),
          size: const Size(360, 640)));
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _streams[playerId]!.stream;
  @override
  Future<void> dispose(int playerId) async {
    await _streams[playerId]!.close();
  }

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppFonts.configure();
  final pixels = image.Image(width: 8, height: 8);
  final png = Uint8List.fromList(image.encodePng(pixels));

  group('publication service using isolated HTTP and auth', () {
    late SupabaseClient client;
    late ContentPublicationService service;
    late String initialToken;
    late List<http.Request> requests;
    late Future<http.Response> Function(http.Request) respond;

    Future<void> signIn(String id,
        {String token = 'token', bool expired = false}) async {
      await client.auth.setInitialSession(jsonEncode({
        'access_token': 'fixture.${base64Url.encode(utf8.encode(jsonEncode({
                  'sub': id,
                  'label': token,
                  'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 +
                      (expired ? -3600 : 3600),
                }))).replaceAll('=', '')}.fixture',
        'refresh_token': 'refresh-$token',
        'token_type': 'bearer',
        'expires_in': 3600,
        'user': {
          'id': id,
          'aud': 'authenticated',
          'created_at': '2026-11-03T00:00:00Z'
        },
      }));
      await Future<void>.delayed(Duration.zero);
    }

    setUp(() async {
      requests = [];
      respond = (_) async => http.Response('', 201);
      final httpClient = MockClient((request) async {
        requests.add(request);
        final response = await respond(request);
        return http.Response.bytes(response.bodyBytes, response.statusCode,
            headers: response.headers, request: request);
      });
      client = SupabaseClient('https://fixture.test', 'fixture-public',
          httpClient: httpClient,
          authOptions: const AuthClientOptions(autoRefreshToken: false));
      service = ContentPublicationService(
          client: client,
          httpClient: httpClient,
          requestTimeout: const Duration(milliseconds: 100));
      await signIn(owner, token: 'owner-token');
      initialToken = client.auth.currentSession!.accessToken;
    });
    tearDown(() async => client.dispose());

    Map<String, dynamic> row() => {
          'id': postId,
          'user_id': owner,
          'caption': 'original draft',
          'media_url': 'https://fixture.test/media.png'
        };

    test('publish pins owner token and row ID', () async {
      final scope = service.captureSession();
      addTearDown(scope.close);
      await service.publish(scope, 'posts', row());
      expect(requests.single.headers['authorization'], 'Bearer $initialToken');
      expect(requests.single.headers['apikey'], 'fixture-public');
      expect(jsonDecode(requests.single.body), row());
    });

    for (final status in ['approved', 'pending']) {
      test('publish returns the saved $status review state', () async {
        respond = (_) async => jsonResponse([
              {'moderation_status': status}
            ], 201);
        final scope = service.captureSession();
        addTearDown(scope.close);
        expect(await service.publish(scope, 'posts', row()), status);
        expect(requests.single.url.path, '/rest/v1/posts');
        expect(
            requests.single.url.queryParameters['select'], 'moderation_status');
        expect(requests.single.headers['prefer'], 'return=representation');
      });
    }

    for (final body in [
      '',
      '[]',
      '{}',
      'not json',
      '[{"moderation_status":7}]'
    ]) {
      test('unreadable insert body "$body" still publishes, status unknown',
          () async {
        respond = (_) async => http.Response(body, 201);
        final scope = service.captureSession();
        addTearDown(scope.close);
        expect(await service.publish(scope, 'stories', row()), isNull);
      });
    }

    test('publication uses its injected transport, not ambient auth transport',
        () async {
      final sent = <http.Request>[];
      final direct = MockClient((request) async {
        sent.add(request);
        return http.Response('', 201);
      });
      addTearDown(direct.close);
      service = ContentPublicationService(client: client, httpClient: direct);
      final scope = service.captureSession();
      addTearDown(scope.close);
      await service.publish(scope, 'posts', row());
      expect(sent.single.url.path, '/rest/v1/posts');
      expect(requests, isEmpty);
    });

    test('expired publication cannot refresh or sign out the ambient login',
        () async {
      await signIn(owner, expired: true);
      final initial = client.auth.currentSession!;
      expect(initial.isExpired, isTrue);
      respond = (_) async => jsonResponse({'message': 'expired fixture'}, 401);
      final scope = service.captureSession();
      addTearDown(scope.close);
      await expectLater(service.publish(scope, 'posts', row()),
          throwsA(isA<PublicationFailure>()));
      expect(requests.single.url.path, '/rest/v1/posts');
      expect(client.auth.currentSession, same(initial));
    });

    test('a late insert response cannot modify a newer login', () async {
      final pending = Completer<http.Response>();
      respond = (_) => pending.future;
      final scope = service.captureSession();
      addTearDown(scope.close);
      final assertion = expectLater(service.publish(scope, 'posts', row()),
          throwsA(isA<PublicationFailure>()));
      await Future<void>.delayed(Duration.zero);
      await signIn(other, token: 'other-token');
      final newer = client.auth.currentSession;
      pending.complete(http.Response('', 201));
      await assertion;
      expect(requests.single.headers['authorization'], 'Bearer $initialToken');
      expect(client.auth.currentSession, same(newer));
    });

    test('story uploads replace inherited header casing with the draft token',
        () async {
      client.auth.headers['authorization'] = 'Bearer wrong-fixture-token';
      client.auth.headers['content-type'] = 'text/plain';
      final scope = service.captureSession();
      addTearDown(scope.close);
      await service.uploadStory(scope, png,
          path: '$owner/$postId.png', contentType: 'image/png');
      expect(requests.single.headers['authorization'], 'Bearer $initialToken');
      expect(requests.single.headers['content-type'], 'image/png');
      expect(requests.single.headers['apikey'], 'fixture-public');
    });

    test('a large story has more time to be sent than a small one', () async {
      respond = (_) async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return http.Response('', 200);
      };
      final scope = service.captureSession();
      addTearDown(scope.close);
      Future<String> send(int bytes) =>
          service.uploadStory(scope, Uint8List(bytes),
              path: '$owner/$postId.mp4', contentType: 'video/mp4');
      await expectLater(send(1000), throwsA(isA<PublicationFailure>()));
      expect(await send(64000), endsWith('$postId.mp4'));
    });

    test(
        'lost response retry recovers exactly the original row without another ID',
        () async {
      var postCalls = 0;
      respond = (request) async {
        if (request.method == 'POST') {
          if (++postCalls == 1) {
            throw const SocketException('private-token-and-url');
          }
          return jsonResponse(
              {'code': '23505', 'message': 'duplicate key'}, 409);
        }
        expect(request.url.queryParameters['id'], 'eq.$postId');
        expect(request.url.queryParameters['user_id'], 'eq.$owner');
        expect(request.url.queryParameters['select'],
            'id,user_id,moderation_status');
        return jsonResponse([
          {'id': postId, 'user_id': owner, 'moderation_status': 'pending'}
        ]);
      };
      final scope = service.captureSession();
      addTearDown(scope.close);
      await expectLater(
          service.publish(scope, 'posts', row()),
          throwsA(isA<PublicationFailure>().having((e) => e.message,
              'safe uncertainty', contains('Нийтлэгдсэн байж болно'))));
      expect(await service.publish(scope, 'posts', row()), 'pending');
      expect(
          requests.where((r) => r.method == 'POST').map((r) => r.body).toSet(),
          hasLength(1));
    });

    for (final existing in [
      <Object>[],
      [
        {'id': postId, 'user_id': other}
      ],
      [
        {'id': 'wrong-id', 'user_id': owner}
      ],
      [
        {'id': postId, 'user_id': owner},
        {'id': postId, 'user_id': other}
      ]
    ]) {
      test(
          'duplicate recovery never accepts missing or wrong-owned row $existing',
          () async {
        respond = (request) async => request.method == 'POST'
            ? jsonResponse({'code': '23505', 'message': 'duplicate'}, 409)
            : jsonResponse(existing);
        final scope = service.captureSession();
        addTearDown(scope.close);
        await expectLater(service.publish(scope, 'stories', row()),
            throwsA(isA<PublicationFailure>()));
      });
    }

    test(
        'account switch and switch back permanently invalidate the original draft',
        () async {
      final scope = service.captureSession();
      addTearDown(scope.close);
      await signIn(other, token: 'other-token');
      await signIn(owner, token: 'new-owner-token');
      expect(scope.isCurrent, isFalse);
      await expectLater(service.publish(scope, 'posts', row()),
          throwsA(isA<PublicationFailure>()));
      expect(requests, isEmpty);
    });

    test(
        'session change during upload rejects late result and keeps original token',
        () async {
      final pending = Completer<http.Response>();
      respond = (_) => pending.future;
      final scope = service.captureSession();
      addTearDown(scope.close);
      final uploading = service.uploadStory(scope, png,
          path: '$owner/$postId.png', contentType: 'image/png');
      final assertion =
          expectLater(uploading, throwsA(isA<PublicationFailure>()));
      await Future<void>.delayed(Duration.zero);
      await signIn(other, token: 'other-token');
      pending.complete(http.Response('', 200));
      await assertion;
      expect(requests.single.headers['authorization'], 'Bearer $initialToken');
    });

    test('foreign owner payload is rejected before network', () async {
      final scope = service.captureSession();
      addTearDown(scope.close);
      await expectLater(
          service.publish(scope, 'posts', {...row(), 'user_id': other}),
          throwsA(isA<PublicationFailure>()));
      expect(requests, isEmpty);
    });

    test('unknown response and HTTP timeout are sanitized', () async {
      respond = (_) => Completer<http.Response>().future;
      final scope = service.captureSession();
      addTearDown(scope.close);
      await expectLater(
          service.publish(scope, 'stories', row()),
          throwsA(isA<PublicationFailure>().having((e) => e.message,
              'uncertainty', contains('Нийтлэгдсэн байж болно'))));
    });

    for (final (status, body) in [
      (400, jsonEncode({'code': 'P0001', 'message': 'content guard'})),
      (401, jsonEncode({'message': 'JWT expired'})),
      (403, jsonEncode({'code': '42501', 'message': 'row-level security'})),
      (409, jsonEncode({'code': '23503', 'message': 'foreign key'})),
      (413, '<html>Payload Too Large</html>'),
    ]) {
      test('a $status refusal is a definite failure with no row lookup',
          () async {
        respond = (_) async => http.Response(body, status);
        final scope = service.captureSession();
        addTearDown(scope.close);
        await expectLater(
            service.publish(scope, 'stories', row()),
            throwsA(isA<PublicationRejected>().having((e) => e.message,
                'neutral message', 'Нийтэлж чадсангүй. Ноорог хэвээр байна.')));
        expect(requests.single.method, 'POST');
      });
    }

    for (final status in [408, 429, 500, 502, 503]) {
      test('a $status answer keeps the "maybe published" failure', () async {
        respond = (_) async => jsonResponse({'message': 'fixture'}, status);
        final scope = service.captureSession();
        addTearDown(scope.close);
        await expectLater(
            service.publish(scope, 'posts', row()),
            throwsA(isA<PublicationFailure>()
                .having(
                    (e) => e, 'not definite', isNot(isA<PublicationRejected>()))
                .having((e) => e.message, 'uncertainty',
                    contains('Нийтлэгдсэн байж болно'))));
        expect(requests.single.method, 'POST');
      });
    }

    test('a failed duplicate lookup stays "maybe published", even on 4xx',
        () async {
      respond = (request) async => request.method == 'POST'
          ? jsonResponse({'code': '23505', 'message': 'duplicate'}, 409)
          : jsonResponse({'message': 'forbidden'}, 403);
      final scope = service.captureSession();
      addTearDown(scope.close);
      await expectLater(
          service.publish(scope, 'posts', row()),
          throwsA(isA<PublicationFailure>().having(
              (e) => e, 'not definite', isNot(isA<PublicationRejected>()))));
      expect(requests, hasLength(2));
    });
  });

  test('image MIME identifies actual bytes and rejects unsupported data', () {
    expect(ContentPublicationService.imageType(png),
        (ext: 'png', mime: 'image/png'));
    expect(
        ContentPublicationService.imageType(
            Uint8List.fromList(image.encodeJpg(pixels))),
        (ext: 'jpg', mime: 'image/jpeg'));
    expect(
        () =>
            ContentPublicationService.imageType(Uint8List.fromList([1, 2, 3])),
        throwsA(isA<PublicationFailure>()));
  });

  group('composer draft and async lifecycle', () {
    const phoneVideo = MethodChannel('night_owl/video');
    late Directory temp;
    late PickedMediaFile media;
    late PickedMediaFile video;
    late ComposerService publisher;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('nightowl-compose-test-');
      final path = '${temp.path}/photo.png';
      await File(path).writeAsBytes(png);
      media = PickedMediaFile(null, path, false);
      final videoPath = '${temp.path}/clip.mp4';
      await File(videoPath).writeAsBytes(png);
      video = PickedMediaFile(XFile(videoPath), videoPath, true);
      publisher = ComposerService(png);
      // The phone keeps the clip as it is, unless a test says otherwise.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(phoneVideo, (_) async => null);
    });
    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(phoneVideo, null);
      await temp.delete(recursive: true);
    });
    Future<void> pump(WidgetTester tester, Widget screen) async {
      await tester.pumpWidget(ProviderScope(child: MaterialApp(home: screen)));
      await tester.pumpAndSettle();
    }

    /// The post composer inside a router, for flows that publish and leave.
    Future<void> pumpRouted(WidgetTester tester) async {
      final router = GoRouter(initialLocation: '/post', routes: [
        GoRoute(
            path: '/post',
            builder: (_, __) => CreatePostScreen(
                publicationService: publisher,
                mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async => [media])),
        GoRoute(
            path: '/feed',
            builder: (_, __) => const Scaffold(body: Text('Feed fixture'))),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(
          ProviderScope(child: MaterialApp.router(routerConfig: router)));
      await tester.pumpAndSettle();
    }

    Future<void> pickPost(WidgetTester tester) async {
      await tester.tap(find.text('Зураг, видео сонгох (10 хүртэл)'));
      await tester.pumpAndSettle();
    }

    void fakeVideoPlayer(WidgetTester tester) {
      final previous = VideoPlayerPlatform.instance;
      VideoPlayerPlatform.instance = _ComposerVideoPlatform();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        VideoPlayerPlatform.instance = previous;
      });
    }

    Future<void> pickReel(WidgetTester tester) async {
      await tester.tap(find.text('Видео сонгох'));
      await tester.pumpAndSettle();
    }

    // The primary publish button is pinned under the scrolling form, so it
    // is always on screen without scrolling.
    Finder publishButton() => find.byKey(const ValueKey('post-publish'));

    void expectOnScreen(WidgetTester tester, Finder finder) {
      final rect = tester.getRect(finder);
      final screen = Offset.zero & tester.view.physicalSize;
      expect(screen.contains(rect.topLeft) && screen.contains(rect.bottomRight),
          isTrue,
          reason: '$rect is not fully inside $screen');
      expect(finder.hitTestable(), findsOneWidget);
    }

    Future<void> revealPublish(WidgetTester tester, String label) async {
      expectOnScreen(tester, publishButton());
      expect(find.descendant(of: publishButton(), matching: find.text(label)),
          findsOneWidget);
    }

    Future<void> tapPublish(WidgetTester tester, String label) async {
      await revealPublish(tester, label);
      await tester.tap(publishButton());
    }

    Future<void> pickStoryImage(WidgetTester tester) async {
      await tester.tap(find.text('Зургийн сан'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
    }

    final storyVenues = <JsonRow>[
      {'ref': other, 'venue_id': other, 'name': 'Community газар'},
      {'ref': 'osm:node:123', 'name': 'Газрын зураг дахь газар'},
    ];
    Future<List<JsonRow>> storyVenueLoader(
            {required String query,
            required int offset,
            required int limit}) async =>
        storyVenues;

    Future<void> chooseStoryVenue(WidgetTester tester, String name) async {
      await tester.tap(find.byKey(const ValueKey('story-location-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'story location can change and be removed before optional publish',
        (tester) async {
      publisher.failure = const PublicationFailure('fixture publish error');
      await pump(
          tester,
          CreateStoryScreen(
              publicationService: publisher,
              imagePicker: () async => png,
              venueLoader: storyVenueLoader));
      await pickStoryImage(tester);
      await chooseStoryVenue(tester, 'Community газар');
      expect(find.text('Community газар'), findsOneWidget);
      await chooseStoryVenue(tester, 'Газрын зураг дахь газар');
      expect(find.text('Community газар'), findsNothing);
      expect(find.text('Газрын зураг дахь газар'), findsOneWidget);
      await tester.tap(find.byTooltip('Байршлыг хасах'));
      await tester.pumpAndSettle();
      expect(find.text('Газрын зураг дахь газар'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('story-share')));
      await tester.pumpAndSettle();
      expect(publisher.rows, hasLength(1));
      expect(publisher.rows.single.containsKey('venue_ref'), isFalse);
      expect(publisher.rows.single.containsKey('venue_id'), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a story photo can be pinched smaller and larger',
        (tester) async {
      await pump(
          tester,
          CreateStoryScreen(
              publicationService: publisher,
              imagePicker: () async => png,
              venueLoader: storyVenueLoader));
      await pickStoryImage(tester);
      final viewer = find.byType(InteractiveViewer);
      expect(viewer, findsOneWidget);
      double scale() => tester
          .widget<InteractiveViewer>(viewer)
          .transformationController!
          .value
          .getMaxScaleOnAxis();
      expect(scale(), 1);
      final center = tester.getCenter(viewer);
      Future<void> pinch(double from, double to) async {
        final a = await tester.startGesture(center - Offset(from, 0));
        final b = await tester.startGesture(center + Offset(from, 0));
        await tester.pump();
        await a.moveTo(center - Offset(to, 0));
        await b.moveTo(center + Offset(to, 0));
        await tester.pump();
        await a.up();
        await b.up();
        await tester.pumpAndSettle();
      }

      await pinch(100, 50);
      expect(scale(), lessThan(1));
      await pinch(40, 140);
      expect(scale(), greaterThan(1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('OSM story location freezes canonical ref across publish retry',
        (tester) async {
      publisher.failure = const PublicationFailure('fixture publish error');
      await pump(
          tester,
          CreateStoryScreen(
              publicationService: publisher,
              imagePicker: () async => png,
              venueLoader: storyVenueLoader));
      await pickStoryImage(tester);
      await chooseStoryVenue(tester, 'Газрын зураг дахь газар');
      await tester.tap(find.byKey(const ValueKey('story-share')));
      await tester.pumpAndSettle();
      expect(publisher.rows.single['venue_ref'], 'osm:node:123');
      expect(publisher.rows.single.containsKey('venue_id'), isFalse);
      await tester.tap(find.byTooltip('Байршлыг хасах'));
      await tester.pumpAndSettle();
      expect(find.text('Газрын зураг дахь газар'), findsOneWidget);
      await tester.tap(find.text('Дахин шалгах'));
      await tester.pumpAndSettle();
      expect(publisher.uploads, 1);
      expect(publisher.rows, hasLength(2));
      expect(publisher.rows[0], publisher.rows[1]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('successful community location publish refreshes map activity',
        (tester) async {
      var loads = 0;
      final container = ProviderContainer(overrides: [
        venueStoryActivityProvider.overrideWith((ref) async {
          loads++;
          return {};
        }),
      ]);
      addTearDown(container.dispose);
      final activity = container.listen(venueStoryActivityProvider, (_, __) {});
      addTearDown(activity.close);
      await container.read(venueStoryActivityProvider.future);
      final router = GoRouter(initialLocation: '/story', routes: [
        GoRoute(
            path: '/story',
            builder: (_, __) => CreateStoryScreen(
                publicationService: publisher,
                imagePicker: () async => png,
                venueLoader: storyVenueLoader)),
        GoRoute(
            path: '/feed',
            builder: (_, __) => const Scaffold(body: Text('Feed fixture'))),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router)));
      await tester.pumpAndSettle();
      await pickStoryImage(tester);
      await chooseStoryVenue(tester, 'Community газар');
      await tester.tap(find.byKey(const ValueKey('story-share')));
      await tester.pumpAndSettle();
      expect(publisher.rows.single['venue_ref'], other);
      expect(publisher.rows.single['venue_id'], other);
      expect(publisher.uploads, 1);
      expect(loads, 2);
      expect(find.text('Feed fixture'), findsOneWidget);
      expect(find.text('Нийтлэгдлээ'), findsOneWidget);
      expect(find.textContaining('Шалгалтад'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    for (final (status, message) in [
      (
        'pending',
        'Шалгалтад байна. Модератор баталсны дараа бусдад харагдана.'
      ),
      (null, 'Хадгалагдлаа'),
    ]) {
      testWidgets('story save reports $status state truthfully',
          (tester) async {
        publisher.status = status;
        final router = GoRouter(initialLocation: '/story', routes: [
          GoRoute(
              path: '/story',
              builder: (_, __) => CreateStoryScreen(
                  publicationService: publisher,
                  imagePicker: () async => png,
                  venueLoader: storyVenueLoader)),
          GoRoute(
              path: '/feed',
              builder: (_, __) => const Scaffold(body: Text('Feed fixture'))),
        ]);
        addTearDown(router.dispose);
        await tester.pumpWidget(
            ProviderScope(child: MaterialApp.router(routerConfig: router)));
        await tester.pumpAndSettle();
        await pickStoryImage(tester);
        await tester.tap(find.byKey(const ValueKey('story-share')));
        await tester.pumpAndSettle();
        expect(publisher.rows, hasLength(1));
        expect(find.text('Feed fixture'), findsOneWidget);
        expect(find.text(message), findsOneWidget);
        expect(find.text('Нийтлэгдлээ'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets(
        'account switch while choosing location cannot attach or publish',
        (tester) async {
      final locations = Completer<List<JsonRow>>();
      Future<List<JsonRow>> loader(
              {required String query,
              required int offset,
              required int limit}) =>
          locations.future;
      await pump(
          tester,
          CreateStoryScreen(
              publicationService: publisher,
              imagePicker: () async => png,
              venueLoader: loader));
      await pickStoryImage(tester);
      await tester.tap(find.byKey(const ValueKey('story-location-picker')));
      await tester.pump();
      publisher.scope.active = false;
      locations.complete(storyVenues);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Community газар'));
      await tester.pumpAndSettle();
      expect(find.text('Community газар'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('story-share')));
      await tester.pumpAndSettle();
      expect(publisher.rows, isEmpty);
      expect(publisher.uploads, 0);
      expect(find.textContaining('Нэвтрэх хаяг өөрчлөгдсөн'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    Future<void> choosePostVenue(WidgetTester tester, String name) async {
      final picker = find.byKey(const ValueKey('post-location-picker'));
      await tester.scrollUntilVisible(picker, 200,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'post location can change and be removed before optional publish',
        (tester) async {
      publisher.failure = const PublicationFailure('fixture publish error');
      await pump(
          tester,
          CreatePostScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async => [media],
              venueLoader: storyVenueLoader));
      await pickPost(tester);
      await choosePostVenue(tester, 'Community газар');
      await choosePostVenue(tester, 'Газрын зураг дахь газар');
      expect(find.text('Community газар'), findsNothing);
      expect(find.text('Газрын зураг дахь газар'), findsOneWidget);
      expect(find.textContaining('7 хоног тооцогдоно'), findsOneWidget);
      final remove = find.byTooltip('Байршлыг хасах');
      await tester.ensureVisible(remove);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.text('Байршил нэмэх (сонголтоор)'), findsOneWidget);
      await tapPublish(tester, 'Хуваалцах');
      await tester.pumpAndSettle();
      expect(publisher.rows, hasLength(1));
      expect(publisher.rows.single.containsKey('venue_ref'), isFalse);
      expect(publisher.rows.single.containsKey('venue_id'), isFalse);
      expect(publisher.rows.single.containsKey('venue_name'), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'OSM post location and ID freeze across duplicate taps and retry',
        (tester) async {
      publisher.pendingPublish = Completer<void>();
      publisher.failure = const PublicationFailure('fixture publish error');
      await pump(
          tester,
          CreatePostScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async => [media],
              venueLoader: storyVenueLoader));
      await pickPost(tester);
      await choosePostVenue(tester, 'Газрын зураг дахь газар');
      await revealPublish(tester, 'Хуваалцах');
      final share = publishButton();
      await tester.tap(share);
      await tester.tap(share);
      await tester.pump();
      expect(publisher.rows, hasLength(1));
      expect(publisher.rows.single['venue_ref'], 'osm:node:123');
      expect(publisher.rows.single['venue_name'], 'Газрын зураг дахь газар');
      expect(publisher.rows.single.containsKey('venue_id'), isFalse);
      final remove = tester.widget<IconButton>(find.byWidgetPredicate(
          (widget) =>
              widget is IconButton && widget.tooltip == 'Байршлыг хасах'));
      expect(remove.onPressed, isNull);
      publisher.pendingPublish!.complete();
      await tester.pumpAndSettle();
      await tapPublish(tester, 'Дахин шалгах');
      await tester.pumpAndSettle();
      expect(publisher.uploads, 1);
      expect(publisher.rows, hasLength(2));
      expect(publisher.rows[0], publisher.rows[1]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('successful community post refreshes map activity',
        (tester) async {
      var loads = 0;
      final container = ProviderContainer(overrides: [
        venueStoryActivityProvider.overrideWith((ref) async {
          loads++;
          return {};
        }),
      ]);
      addTearDown(container.dispose);
      final activity = container.listen(venueStoryActivityProvider, (_, __) {});
      addTearDown(activity.close);
      await container.read(venueStoryActivityProvider.future);
      final router = GoRouter(initialLocation: '/post', routes: [
        GoRoute(
            path: '/post',
            builder: (_, __) => CreatePostScreen(
                publicationService: publisher,
                mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async => [media],
                venueLoader: storyVenueLoader)),
        GoRoute(
            path: '/feed',
            builder: (_, __) => const Scaffold(body: Text('Feed fixture'))),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router)));
      await tester.pumpAndSettle();
      await pickPost(tester);
      await choosePostVenue(tester, 'Community газар');
      await tapPublish(tester, 'Хуваалцах');
      await tester.pumpAndSettle();
      expect(publisher.rows.single['venue_ref'], other);
      expect(publisher.rows.single['venue_id'], other);
      expect(publisher.uploads, 1);
      expect(loads, 2);
      expect(find.text('Feed fixture'), findsOneWidget);
      expect(find.text('Нийтлэгдлээ'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'post ignores a location picked after the captured account changes',
        (tester) async {
      final locations = Completer<List<JsonRow>>();
      var pickerLoads = 0;
      Future<List<JsonRow>> loader(
          {required String query, required int offset, required int limit}) {
        pickerLoads++;
        return locations.future;
      }

      await pump(
          tester,
          CreatePostScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async => [media],
              venueLoader: loader));
      await pickPost(tester);
      final picker = find.byKey(const ValueKey('post-location-picker'));
      await tester.scrollUntilVisible(picker, 200,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(picker);
      await tester.pump();
      expect(pickerLoads, 1);
      publisher.scope.active = false;
      locations.complete(storyVenues);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Community газар'));
      await tester.pumpAndSettle();
      expect(find.text('Community газар'), findsNothing);
      await tapPublish(tester, 'Хуваалцах');
      await tester.pumpAndSettle();
      expect(publisher.rows, isEmpty);
      expect(publisher.uploads, 0);
      // The error is pinned right above the publish button, where the user is.
      expect(find.textContaining('Нэвтрэх хаяг өөрчлөгдсөн'), findsOneWidget);
      expectOnScreen(tester, find.textContaining('Нэвтрэх хаяг өөрчлөгдсөн'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('post gallery stops at the free photo slots', (tester) async {
      final asks = <String>[];
      await pump(
          tester,
          CreatePostScreen(
              publicationService: publisher,
              mediaPicker: (
                  {bool multiple = true,
                  int? limit,
                  bool imagesOnly = false}) async {
                asks.add('multiple=$multiple limit=$limit images=$imagesOnly');
                return [media];
              }));
      await pickPost(tester);
      // A new post: photos or one video, at most 10 items in the gallery.
      expect(asks, ['multiple=true limit=10 images=false']);
      // The + tile adds up to the 9 free slots (photos or videos: a post
      // carousel takes up to five videos).
      final add = find.byIcon(AppIcons.add);
      expect(add, findsOneWidget);
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(asks.last, 'multiple=true limit=9 images=false');
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'post picker prevents duplicate opens and ignores completion after dispose',
        (tester) async {
      final pending = Completer<List<PickedMediaFile>>();
      var picks = 0;
      await pump(
          tester,
          CreatePostScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) {
                picks++;
                return pending.future;
              }));
      await tester.tap(find.text('Зураг, видео сонгох (10 хүртэл)'));
      await tester.tap(find.text('Зураг, видео сонгох (10 хүртэл)'));
      expect(picks, 1);
      await tester.pumpWidget(const SizedBox());
      pending.complete([media]);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('left without an answer, the lists of posts are asked again',
        (tester) async {
      publisher.failure =
          const PublicationFailure('Нийтлэгдсэн байж болно. Дахин шалгана уу.');
      await pumpRouted(tester);
      await pickPost(tester);
      await tapPublish(tester, 'Хуваалцах');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Хаах'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Гарах'));
      await tester.pumpAndSettle();
      final feed = tester.element(find.text('Feed fixture'));
      expect(ProviderScope.containerOf(feed).read(postsVersionProvider), 1);
    });

    testWidgets(
        'post draft cancel preserves caption and pending insert retries frozen row once',
        (tester) async {
      publisher.pendingPublish = Completer<void>();
      publisher.failure =
          const PublicationFailure('Нийтлэгдсэн байж болно. Дахин шалгана уу.');
      await pump(
          tester,
          CreatePostScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async => [media]));
      await pickPost(tester);
      // The caption field sits below the media preview in the lazy form.
      await tester.scrollUntilVisible(find.byType(TextField), 200,
          scrollable: find.byType(Scrollable).first);
      await tester.enterText(
          find.byType(TextField).first, 'my original caption');
      await tester.tap(find.byTooltip('Хаах'));
      await tester.pumpAndSettle();
      expect(find.text('Нооргоос гарах уу?'), findsOneWidget);
      await tester.tap(find.text('Үргэлжлүүлэх'));
      await tester.pumpAndSettle();
      expect(find.text('my original caption'), findsOneWidget);
      await revealPublish(tester, 'Хуваалцах');
      final share = publishButton();
      await tester.tap(share);
      await tester.tap(share);
      await tester.pump();
      expect(publisher.uploads, 1);
      expect(publisher.rows, hasLength(1));
      expect(tester.widget<TextField>(find.byType(TextField).first).enabled,
          isFalse);
      publisher.pendingPublish!.complete();
      await tester.pumpAndSettle();
      await tapPublish(tester, 'Дахин шалгах');
      await tester.pumpAndSettle();
      expect(publisher.uploads, 1);
      expect(publisher.rows, hasLength(2));
      expect(publisher.rows[0], publisher.rows[1]);
      expect(publisher.rows.last['caption'], 'my original caption');
      expect(tester.takeException(), isNull);
    });

    testWidgets('account switch during post upload never inserts a row',
        (tester) async {
      publisher.pendingUpload = Completer<String>();
      await pump(
          tester,
          CreatePostScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async => [media]));
      await pickPost(tester);
      await tapPublish(tester, 'Хуваалцах');
      await tester.pump();
      publisher.scope.active = false;
      publisher.pendingUpload!.complete('https://fixture.test/media.png');
      await tester.pumpAndSettle();
      expect(publisher.rows, isEmpty);
      // The error is pinned right above the publish button, where the user is.
      expect(find.textContaining('Нэвтрэх хаяг өөрчлөгдсөн'), findsOneWidget);
      expectOnScreen(tester, find.textContaining('Нэвтрэх хаяг өөрчлөгдсөн'));
      expect(
          tester
                  .getBottomLeft(
                      find.textContaining('Нэвтрэх хаяг өөрчлөгдсөн'))
                  .dy <
              tester.getTopLeft(publishButton()).dy,
          isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Reel picker is single-video and ignores a changed account',
        (tester) async {
      final pending = Completer<List<PickedMediaFile>>();
      var picks = 0;
      await pump(
          tester,
          CreateReelScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true}) {
                expect(multiple, isFalse);
                picks++;
                return pending.future;
              }));
      await tester.tap(find.text('Видео сонгох'));
      await tester.tap(find.text('Видео сонгох'));
      expect(picks, 1);
      publisher.scope.active = false;
      pending.complete([video]);
      await tester.pumpAndSettle();
      expect(find.text('Видео сонгох'), findsOneWidget);
      expect(publisher.uploads, 0);
      expect(publisher.rows, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'a post of words only publishes the drawn card and keeps the keyboard',
        (tester) async {
      await pumpRouted(tester);
      GradientButton share() => tester
          .widget<GradientButton>(find.byKey(const ValueKey('post-publish')));
      // Nothing chosen and nothing written: there is nothing to share yet.
      expect(share().onPressed, isNull);
      expect(find.byKey(const ValueKey('text-post-card')), findsNothing);

      final field = find.byType(TextField).first;
      await tester.tap(field);
      await tester.enterText(field, 'Сайн уу, шөнийн шувууд!');
      await tester.pump();
      expect(find.byKey(const ValueKey('text-post-card')), findsOneWidget);
      // The card appearing must not rebuild the field: typing continues.
      expect(
          tester.widget<TextField>(field).focusNode?.hasFocus ??
              tester.testTextInput.isVisible,
          isTrue);
      expect(share().onPressed, isNotNull);

      // Below the pinned publish button's top edge until scrolled to.
      final style =
          find.byKey(const ValueKey('text-post-style-2'), skipOffstage: false);
      await tester.ensureVisible(style);
      await tester.pump();
      await tester.tap(style);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('post-publish')));
      await tester.pumpAndSettle();

      expect(publisher.textPosts, [('Сайн уу, шөнийн шувууд!', 2)]);
      expect(publisher.uploads, 1);
      expect(publisher.uploadPaths.single, endsWith('_0.jpg'));
      expect(publisher.uploadContentTypes.single, 'image/jpeg');
      final row = publisher.rows.single;
      // The words are on the card; they are not repeated under it.
      expect(row['caption'], '');
      expect(row['media_type'], 'image');
      expect(row['media_urls'], hasLength(1));
      expect(row['media_url'], isNotNull);
      expect(find.text('Feed fixture'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('choosing a photo replaces the words-only card',
        (tester) async {
      await pumpRouted(tester);
      await tester.enterText(find.byType(TextField).first, 'caption text');
      await tester.pump();
      final pick =
          find.byKey(const ValueKey('text-post-pick-media'), skipOffstage: false);
      await tester.ensureVisible(pick);
      await tester.pump();
      await tester.tap(pick);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('text-post-card')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('post-publish')));
      await tester.pumpAndSettle();
      // An ordinary photo post: the text is its caption again.
      expect(publisher.textPosts, isEmpty);
      expect(publisher.rows.single['caption'], 'caption text');
    });

    testWidgets('Reel rejects an image returned by a media picker',
        (tester) async {
      await pump(
          tester,
          CreateReelScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true}) async => [media]));
      await pickReel(tester);
      expect(find.text('Видео сонгох'), findsOneWidget);
      expect(find.text('400MB хүртэл MP4, MOV эсвэл WebM видео сонгоно уу.'),
          findsOneWidget);
      final share = tester
          .widget<GradientButton>(find.byKey(const ValueKey('post-publish')));
      expect(share.onPressed, isNull);
      expect(publisher.uploads, 0);
      expect(publisher.rows, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a post takes several videos with photos as one carousel',
        (tester) async {
      fakeVideoPlayer(tester);
      final second = PickedMediaFile(
          null, video.previewUrl.replaceFirst('clip.mp4', 'clip2.mp4'), true);
      // Real file work runs outside the test clock.
      await tester.runAsync(() => File(second.previewUrl).writeAsBytes(png));
      final router = GoRouter(initialLocation: '/post', routes: [
        GoRoute(
            path: '/post',
            builder: (_, __) => CreatePostScreen(
                publicationService: publisher,
                mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async =>
                    [video, second, media])),
        GoRoute(
            path: '/feed',
            builder: (_, __) => const Scaffold(body: Text('Feed fixture'))),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(
          ProviderScope(child: MaterialApp.router(routerConfig: router)));
      await tester.pumpAndSettle();
      await pickPost(tester);
      // All three kept: two videos and a photo, not just the first video.
      expect(find.text('1/3'), findsOneWidget);
      expect(find.textContaining('алгаслаа'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('post-publish')));
      await tester.pumpAndSettle();
      expect(publisher.uploadContentTypes.where((type) => type != 'image/jpeg'),
          ['video/mp4', 'video/mp4']);
      expect(publisher.rows, hasLength(1));
      final row = publisher.rows.single;
      expect(row['media_urls'], hasLength(3));
      final files = publisher.uploadPaths
          .where((path) => !path.endsWith('.thumb.jpg'))
          .toList();
      expect(files, hasLength(3));
      expect(files[0], endsWith('_0.mp4'));
      expect(files[1], endsWith('_1.mp4'));
      expect(files[2], endsWith('_2.jpg'));
      // A carousel, so it does not count as a single reel.
      expect(row['media_type'], 'image');
      expect(find.text('Feed fixture'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a photo post can carry one of the app\'s songs',
        (tester) async {
      await pumpRouted(tester);
      await pickPost(tester);
      final picker = find.byKey(const ValueKey('post-music-picker'));
      await tester.scrollUntilVisible(picker, 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('Дуу нэмэх (сонголтоор)'), findsOneWidget);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      // The tracks are listed; the fifth one is chosen.
      expect(find.byKey(const ValueKey('post-song-0')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('post-song-4')));
      await tester.pumpAndSettle();
      expect(find.text('Хотын гэрэл · Night Owl'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('post-publish')));
      await tester.pumpAndSettle();
      expect(publisher.rows.single['music_title'], 'Хотын гэрэл');
      expect(publisher.rows.single['music_artist'], 'Night Owl');
      expect(find.text('Feed fixture'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a post with a video offers no song and sends none',
        (tester) async {
      fakeVideoPlayer(tester);
      await pump(
          tester,
          CreatePostScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async => [media, video]));
      await pickPost(tester);
      expect(find.byKey(const ValueKey('post-music-picker')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('more than five videos in one post are left out with a note',
        (tester) async {
      fakeVideoPlayer(tester);
      final clips = [
        for (var i = 0; i < 7; i++)
          PickedMediaFile(null, '${video.previewUrl}.$i.mp4', true)
      ];
      await tester.runAsync(() async {
        for (final clip in clips) {
          await File(clip.previewUrl).writeAsBytes(png);
        }
      });
      await pump(
          tester,
          CreatePostScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async => clips));
      await pickPost(tester);
      expect(find.text('1/5'), findsOneWidget);
      expect(find.textContaining('5 видео'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Reel account change during upload never inserts a row',
        (tester) async {
      fakeVideoPlayer(tester);
      publisher.pendingUpload = Completer<String>();
      await pump(
          tester,
          CreateReelScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true}) async => [video]));
      await pickReel(tester);
      await tester.tap(find.byKey(const ValueKey('post-publish')));
      await tester.pump();
      expect(publisher.uploads, 1);
      expect(publisher.uploadPaths.single, startsWith('$owner/'));
      expect(publisher.uploadContentTypes.single, 'video/mp4');
      publisher.scope.active = false;
      publisher.pendingUpload!.complete('https://fixture.test/clip.mp4');
      await tester.pumpAndSettle();
      expect(publisher.rows, isEmpty);
      expect(find.textContaining('Нэвтрэх хаяг өөрчлөгдсөн'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('while a video is made smaller it says so, not 0%',
        (tester) async {
      fakeVideoPlayer(tester);
      final making = Completer<void>();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(phoneVideo,
          (call) async {
        if (call.method == 'compress') await making.future;
        return null;
      });
      publisher.pendingUpload = Completer<String>();
      publisher.failure = const PublicationFailure('fixture publish error');
      await pump(
          tester,
          CreatePostScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async => [media, video]));
      await pickPost(tester);
      await tapPublish(tester, 'Хуваалцах (2)');
      await tester.pump();
      expect(find.text('0%'), findsOneWidget, reason: 'the photo is sent');
      publisher.pendingUpload!.complete('https://fixture.test/media.png');
      await tester.pump();
      expect(find.text('Медиа бэлдэж байна… 2/2'), findsOneWidget);
      expect(find.textContaining('%'), findsNothing);
      making.complete();
      await tester.pumpAndSettle();
      expect(publisher.rows, hasLength(1));
    });

    testWidgets('a video filter is put on the uploaded video, or nothing is',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      fakeVideoPlayer(tester);
      final asked = <Object?>[];
      var works = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(phoneVideo,
          (call) async {
        if (call.method != 'compress') return null;
        asked.add((call.arguments as Map)['matrix']);
        if (!works) throw PlatformException(code: 'export');
        return '${video.previewUrl}.filtered.mp4';
      });
      publisher.failure = const PublicationFailure('fixture publish error');
      await pump(
          tester,
          CreateReelScreen(
              publicationService: publisher,
              mediaPicker: ({bool multiple = true}) async => [video]));
      await pickReel(tester);
      expect(find.byType(VideoFilterStrip), findsNothing);
      await tester.tap(find.byKey(const ValueKey('post-filter-video')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('video-filter-1')));
      await tester.pumpAndSettle();
      final share = find.byKey(const ValueKey('post-publish'));
      await tester.tap(share);
      await tester.pumpAndSettle();
      // The plain video never goes out in place of the chosen look.
      expect(publisher.uploads, 0);
      expect(publisher.rows, isEmpty);
      works = true;
      await tester.tap(share);
      await tester.pumpAndSettle();
      expect(asked, [kPhotoFilters[1].matrix, kPhotoFilters[1].matrix]);
      expect(publisher.uploadContentTypes, ['video/mp4']);
      expect(publisher.rows, hasLength(1));
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets(
        'Reel uncertain publish retries the same ID and venue then returns to Reels',
        (tester) async {
      fakeVideoPlayer(tester);
      publisher.pendingPublish = Completer<void>();
      publisher.failure =
          const PublicationFailure('Нийтлэгдсэн байж болно. Дахин шалгана уу.');
      final router = GoRouter(initialLocation: '/compose', routes: [
        GoRoute(
            path: '/compose',
            builder: (_, __) => CreateReelScreen(
                publicationService: publisher,
                mediaPicker: ({bool multiple = true}) async => [video],
                venueLoader: storyVenueLoader)),
        GoRoute(
            path: '/reels',
            builder: (_, state) => Scaffold(
                body: Text(
                    'Reels fixture ${state.uri.queryParameters['id']}'))),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(
          ProviderScope(child: MaterialApp.router(routerConfig: router)));
      await tester.pumpAndSettle();
      await pickReel(tester);
      await tester.enterText(find.byType(TextField).first, 'Original Reel');
      await choosePostVenue(tester, 'Газрын зураг дахь газар');
      expect(find.textContaining('7 хоног тооцогдоно'), findsOneWidget);
      final share = find.byKey(const ValueKey('post-publish'));
      await tester.tap(share);
      await tester.tap(share);
      await tester.pump();
      expect(publisher.rows, hasLength(1));
      expect(publisher.rows.single['user_id'], owner);
      expect(publisher.rows.single['media_type'], 'video');
      expect(publisher.rows.single['caption'], 'Original Reel');
      expect(publisher.rows.single['venue_ref'], 'osm:node:123');
      expect(publisher.rows.single.containsKey('venue_id'), isFalse);
      expect(publisher.rows.single['id'], isNotEmpty);
      expect(
          tester
              .widget<IconButton>(find.byWidgetPredicate((widget) =>
                  widget is IconButton && widget.tooltip == 'Байршлыг хасах'))
              .onPressed,
          isNull);
      publisher.pendingPublish!.complete();
      await tester.pumpAndSettle();
      publisher.failure = null;
      await tester.tap(find.widgetWithText(GradientButton, 'Дахин шалгах'));
      await tester.pumpAndSettle();
      expect(publisher.uploads, 1);
      expect(publisher.rows, hasLength(2));
      expect(publisher.rows.first, publisher.rows.last);
      expect(find.text('Reels fixture ${publisher.rows.last['id']}'),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });
    // Large text is applied after picking: the empty picker placeholder has
    // its own fixed-height layout, unrelated to the pinned footer.
    for (final textScale in [1.0, 2.0]) {
      testWidgets(
          'publish button is visible without scrolling on a 320x640 phone (text x$textScale)',
          (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final scale = ValueNotifier<double>(1);
        addTearDown(scale.dispose);
        await tester.pumpWidget(ProviderScope(
            child: MaterialApp(
                builder: (context, child) => ValueListenableBuilder<double>(
                    valueListenable: scale,
                    builder: (context, value, _) => MediaQuery(
                        data: MediaQuery.of(context)
                            .copyWith(textScaler: TextScaler.linear(value)),
                        child: child!)),
                home: CreatePostScreen(
                    publicationService: publisher,
                    mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async =>
                        [media, media, media]))));
        await tester.pumpAndSettle();
        await pickPost(tester);
        scale.value = textScale;
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.byType(TextField), 200,
            scrollable: find.byType(Scrollable).first);
        await tester.enterText(find.byType(TextField).first,
            'line one\nline two\nline three\nline four');
        await tester.pumpAndSettle();
        // The form (preview, thumbnails, caption, location) is taller than
        // the screen, yet the single publish action needs no scrolling.
        final form =
            tester.state<ScrollableState>(find.byType(Scrollable).first);
        expect(form.position.maxScrollExtent, greaterThan(0));
        form.position.jumpTo(0);
        await tester.pumpAndSettle();
        await revealPublish(tester, 'Хуваалцах (3)');
        expect(tester.widget<GradientButton>(publishButton()).onPressed,
            isNotNull);
        // The last form field can still scroll fully into view above it.
        final hint = find.textContaining('Байршилтай пост газрын хэмнэлд');
        await tester.scrollUntilVisible(hint, 200,
            scrollable: find.byType(Scrollable).first);
        await tester.pumpAndSettle();
        expect(tester.getBottomLeft(hint).dy,
            lessThanOrEqualTo(tester.getTopLeft(publishButton()).dy));
        expectOnScreen(tester, publishButton());
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets(
        'story upload preserves media on error and freezes a single publish attempt',
        (tester) async {
      publisher.pendingPublish = Completer<void>();
      publisher.failure =
          const PublicationFailure('Нийтлэгдсэн байж болно. Дахин шалгана уу.');
      await pump(
          tester,
          CreateStoryScreen(
              publicationService: publisher, imagePicker: () async => png));
      await tester.tap(find.text('Зургийн сан'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('story-share')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('story-share')));
      await tester.tap(find.byKey(const ValueKey('story-share')));
      await tester.pump();
      expect(publisher.uploads, 1);
      expect(publisher.rows, hasLength(1));
      publisher.pendingPublish!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsWidgets);
      await tester.tap(find.text('Дахин шалгах'));
      await tester.pumpAndSettle();
      expect(publisher.uploads, 1);
      expect(publisher.rows, hasLength(2));
      expect(publisher.rows[0], publisher.rows[1]);
      expect(tester.takeException(), isNull);
    });

    // Sheets open on the ROOT navigator (showAppSheet). The editor sits in a
    // nested navigator here, like a page under the shell: closing the sheet
    // with the page's context would pop the editor and leave the sheet open.
    testWidgets('story sticker sheet closes itself and keeps the editor open',
        (tester) async {
      await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
              home: Navigator(
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (_) => CreateStoryScreen(
                          publicationService: publisher,
                          imagePicker: () async => png))))));
      await tester.pumpAndSettle();
      await pickStoryImage(tester);
      await tester.tap(find.byIcon(Icons.emoji_emotions_outlined));
      await tester.pumpAndSettle();
      // One title row, without an emoji in the chrome.
      expect(find.text('Owl stickers'), findsOneWidget);
      await tester
          .tap(find.byKey(ValueKey('owl-sticker-${kOwlStickers.first}')));
      await tester.pumpAndSettle();
      expect(find.text('Owl stickers'), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byKey(const ValueKey('story-share')), findsOneWidget);
      // The sticker is now on the canvas, as its picture.
      expect(
          find.byWidgetPredicate(
              (w) => w is OwlSticker && w.text == kOwlStickers.first),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'small story picker wraps at large text and late picker result is ignored',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final pending = Completer<Uint8List?>();
      await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
              home: MediaQuery(
                  data: const MediaQueryData(
                      size: Size(320, 640), textScaler: TextScaler.linear(1.6)),
                  child: CreateStoryScreen(
                      publicationService: publisher,
                      imagePicker: () => pending.future)))));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Зургийн сан'));
      await tester.pumpWidget(const SizedBox());
      pending.complete(png);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
