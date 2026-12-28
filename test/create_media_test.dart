import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as image;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:night_owl_ub/core/theme/app_fonts.dart';
import 'package:night_owl_ub/features/feed/screens/create_story_screen.dart';
import 'package:night_owl_ub/features/feed/widgets/story_video.dart';
import 'package:night_owl_ub/features/post/screens/create_post_screen.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// On a phone the post, story and reel screens open on the phone's own picker:
/// it shows the newest photos and videos at once and needs no permission.
final _jpeg =
    Uint8List.fromList(image.encodeJpg(image.Image(width: 8, height: 8)));

class _Session extends PublicationSession {
  @override
  String get ownerId => '10000000-0000-0000-0000-000000000001';
  @override
  String get token => 'captured-token';
  @override
  bool get isCurrent => true;
  @override
  void close() {}
}

class _Publisher extends ContentPublicationService {
  final _session = _Session();
  @override
  PublicationSession captureSession() => _session;
}

/// The phone's own picker. Each call takes the next of [answers]; none left
/// means the person backed out.
class _Picker extends ImagePickerPlatform {
  final calls = <String>[];
  final answers = <List<XFile>>[];

  List<XFile> _answer(String call) {
    calls.add(call);
    return answers.isEmpty ? const [] : answers.removeAt(0);
  }

  @override
  Future<List<XFile>> getMedia({required MediaOptions options}) async =>
      _answer('media ${options.allowMultiple ? options.limit : 'one'}');

  @override
  Future<XFile?> getVideo(
          {required ImageSource source,
          CameraDevice preferredCameraDevice = CameraDevice.rear,
          Duration? maxDuration}) async =>
      _answer('video ${source.name}').firstOrNull;
}

/// Every video is [length] long.
class _Player extends VideoPlayerPlatform {
  Duration length = const Duration(seconds: 15);
  final _streams = <int, StreamController<VideoEvent>>{};

  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async {
    final id = _streams.length + 1;
    _streams[id] = StreamController<VideoEvent>()
      ..add(VideoEvent(
          eventType: VideoEventType.initialized,
          duration: length,
          size: const Size(360, 640)));
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _streams[playerId]!.stream;
  @override
  Future<void> dispose(int playerId) async => _streams[playerId]!.close();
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
  Widget buildView(int playerId) => const SizedBox.expand();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppFonts.configure();
  late Directory folder;
  late _Picker picker;
  late _Player player;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('nightowl-create-test-');
    ImagePickerPlatform.instance = picker = _Picker();
    VideoPlayerPlatform.instance = player = _Player();
    // This phone has no camera.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/camera'), (_) async => []);
  });
  tearDown(() {
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows can still hold a picture that was just shown.
    }
  });

  XFile file(String name) {
    final path = '${folder.path}/$name';
    File(path).writeAsBytesSync(_jpeg);
    return XFile(path);
  }

  Future<void> open(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(initialLocation: '/feed', routes: [
      GoRoute(
          path: '/feed', builder: (_, __) => const Scaffold(body: Text('Feed'))),
      GoRoute(path: '/create', builder: (_, __) => screen),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)));
    unawaited(router.push('/create'));
    await tester.pumpAndSettle();
  }

  /// Reading a file and checking a picture are real work, and slower while the
  /// other tests run: with [until] it is waited for, 6 s at most.
  Future<void> work(WidgetTester tester, {Finder? until}) async {
    for (var i = 0; i < (until == null ? 10 : 200); i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
      if (until != null && until.evaluate().isNotEmpty) return;
    }
  }

  testWidgets('a new post starts with the photos; "+" offers what still fits',
      (tester) async {
    picker.answers
      ..add([file('a.jpg'), file('b.jpg')])
      ..add([file('c.jpg')]);
    await open(tester, CreatePostScreen(publicationService: _Publisher()));
    expect(picker.calls, ['media 10']);
    expect(find.text('Хуваалцах (2)'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('post-add-media')));
    await tester.pumpAndSettle();
    expect(picker.calls, ['media 10', 'media 8']);
    expect(find.text('Хуваалцах (3)'), findsOneWidget);
  });

  testWidgets('backing out leaves the form, for the camera or only words',
      (tester) async {
    await open(
        tester,
        CreatePostScreen(
            publicationService: _Publisher(),
            camera: ({required bool video}) async => const []));
    expect(picker.calls, ['media 10']);
    expect(find.byKey(const ValueKey('post-take-photo')), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Өнөө шөнө');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('text-post-card')), findsOneWidget);
    expect(picker.calls, hasLength(1), reason: 'it opens by itself only once');
    await tester.pumpWidget(const SizedBox());

    // With nothing written, back closes the screen without a question.
    await open(tester, CreatePostScreen(publicationService: _Publisher()));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Feed'), findsOneWidget);
  });

  testWidgets('a reel starts with the videos', (tester) async {
    picker.answers.add([file('clip.mp4')]);
    await open(
        tester,
        CreatePostScreen(
            videoOnly: true, publicationService: _Publisher()));
    expect(picker.calls, ['video gallery']);
    expect(find.text('Богино видео хуваалцах'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a story starts with photos and videos together',
      (tester) async {
    // No camera on this device: the picker and the rest are offered.
    await open(tester, CreateStoryScreen(publicationService: _Publisher()));
    expect(picker.calls, isEmpty);
    expect(find.text('Камер'), findsOneWidget);
    expect(find.text('Видео сан'), findsNothing);

    picker.answers.add([file('a.jpg')]);
    await tester.tap(find.text('Зураг, видео'));
    await work(tester, until: find.byKey(const ValueKey('story-share')));
    expect(picker.calls, ['media one']);
    expect(find.byKey(const ValueKey('story-share')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a video too long for a story is refused before the work on it',
      (tester) async {
    const video = MethodChannel('night_owl/video');
    var made = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(video,
        (call) async {
      if (call.method == 'compress') made++;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(video, null));

    player.length = const Duration(seconds: 61);
    picker.answers.add([file('long.mp4')]);
    await open(tester, CreateStoryScreen(publicationService: _Publisher()));
    await tester.tap(find.text('Зураг, видео'));
    await work(tester, until: find.textContaining('60 секундээс урт'));
    expect(find.textContaining('60 секундээс урт'), findsOneWidget);
    expect(find.byKey(const ValueKey('story-share')), findsNothing);
    expect(made, 0);

    player.length = const Duration(seconds: 12);
    picker.answers.add([file('short.mp4')]);
    await tester.tap(find.text('Зураг, видео'));
    await work(tester, until: find.byKey(const ValueKey('story-share')));
    expect(find.byKey(const ValueKey('story-share')), findsOneWidget);
    expect(made, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a story video is heard and written on as others will see it',
      (tester) async {
    picker.answers.add([file('clip.mp4')]);
    await open(tester, CreateStoryScreen(publicationService: _Publisher()));
    await tester.tap(find.text('Зураг, видео'));
    await work(tester, until: find.byKey(const ValueKey('story-share')));
    bool muted() => tester
        .widget<StoryVideoView>(find.byType(StoryVideoView))
        .muted!
        .value;
    expect(muted(), isFalse);
    await tester.tap(find.byTooltip('Дуу хаах'));
    await tester.pump();
    expect(muted(), isTrue);

    // Its words are not drawn into it: the viewer writes them where the
    // author put them, in the middle at first.
    await tester.tap(find.byIcon(Icons.text_fields_rounded));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField), 'Өнөө орой');
    await tester.tap(find.text('Болсон'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final words = find.text('Өнөө орой', findRichText: true);
    expect(tester.getCenter(words).dy, closeTo(844 * 0.45, 2));
    await tester.drag(words, const Offset(0, 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getCenter(words).dy, greaterThan(844 * 0.45 + 60));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a large video too long for a post is refused at once',
      (tester) async {
    player.length = const Duration(minutes: 3);
    final large = file('large.mp4');
    File(large.path).openSync(mode: FileMode.append)
      ..truncateSync(51 * 1024 * 1024)
      ..closeSync();
    picker.answers
      ..add([large])
      ..add([file('small.mp4')]);
    await open(
        tester,
        CreatePostScreen(
            videoOnly: true, publicationService: _Publisher()));
    expect(find.text('Видео хэт урт байна. 2 минутаас богино видео сонгоно уу.'),
        findsOneWidget);
    // As long, but small enough to be sent as it is.
    await tester.tap(find.text('Видео сонгох'));
    await tester.pumpAndSettle();
    expect(picker.calls, hasLength(2));
    expect(find.text('Видео сонгох'), findsNothing);
    expect(find.textContaining('хэт урт'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a post shared to the story does not ask for another photo',
      (tester) async {
    await open(
        tester,
        CreateStoryScreen(
            publicationService: _Publisher(),
            initialImage: _jpeg,
            sharedPostId: '20000000-0000-0000-0000-000000000002'));
    await work(tester);
    expect(picker.calls, isEmpty);
    expect(find.byKey(const ValueKey('story-share')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
