import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:night_owl_ub/core/widgets/network_video.dart';
import 'package:night_owl_ub/core/widgets/video_view_io.dart' as native;
import 'package:night_owl_ub/core/constants/app_constants.dart';
import 'package:night_owl_ub/core/services/media_access.dart';
import 'package:night_owl_ub/core/services/screen_awake.dart';
import 'package:night_owl_ub/features/dm/widgets/voice_message.dart';
import 'package:night_owl_ub/features/feed/screens/feed_viewer_screen.dart';
import 'package:night_owl_ub/features/feed/widgets/story_video.dart';
import 'package:night_owl_ub/features/feed/widgets/story_video_io.dart'
    as story_io;
import 'package:night_owl_ub/models/post.dart';

class _Player extends VideoPlayerPlatform {
  final streams = <int, StreamController<VideoEvent>>{};
  final playing = <int, bool>{};
  final positions = <int, Duration>{};
  final seeks = <int, Duration>{};
  int created = 0;
  bool initialize = true;
  final sources = <DataSource>[];
  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async {
    sources.add(dataSource);
    final id = ++created;
    streams[id] = StreamController<VideoEvent>();
    if (initialize) {
      streams[id]!.add(VideoEvent(
          eventType: VideoEventType.initialized,
          duration: const Duration(seconds: 30),
          size: const Size(640, 360)));
    }
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => streams[playerId]!.stream;
  @override
  Future<void> dispose(int playerId) async {
    await streams[playerId]!.close();
  }

  @override
  Future<void> play(int playerId) async {
    playing[playerId] = true;
  }

  @override
  Future<void> pause(int playerId) async {
    playing[playerId] = false;
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    seeks[playerId] = position;
    positions[playerId] = position;
  }

  @override
  Future<Duration> getPosition(int playerId) async =>
      positions[playerId] ?? Duration.zero;
  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const SizedBox.expand();
}

class _Awake extends ScreenAwake {
  final log = <String>[];
  @override
  void hold() => log.add('hold');
  @override
  void release() => log.add('release');
}

void main() {
  late _Player player;
  setUp(() {
    player = _Player();
    VideoPlayerPlatform.instance = player;
    // Stream by default; the device-cache test below installs its own.
    native.videoFileCache = null;
    native.videoFileKeep = (_, __) {};
  });
  Future<void> show(WidgetTester tester, Widget video) async {
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            home: Scaffold(
                body: SizedBox(width: 320, height: 400, child: video)))));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  Future<void> step(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
  }

  void go(WidgetTester tester, List<AppLifecycleState> states) =>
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
  // Android's notification shade, a permission question, the share window.
  const shade = [AppLifecycleState.inactive, AppLifecycleState.resumed];

  testWidgets('a video that is ready after the app was left waits for it',
      (tester) async {
    player.initialize = false;
    await show(
        tester,
        const NetworkVideo(
            url: 'https://media.test/clip.mp4', autoplay: true));
    go(tester, away);
    player.streams[1]!.add(VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 30),
        size: const Size(640, 360)));
    await step(tester);
    expect(player.playing[1], isFalse, reason: 'nobody sees it');
    go(tester, back);
    await step(tester);
    expect(player.playing[1], isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('what was stopped, covered or has ended stays so after the shade',
      (tester) async {
    final covered = ValueNotifier(false);
    addTearDown(covered.dispose);
    await show(
        tester,
        ValueListenableBuilder<bool>(
            valueListenable: covered,
            child: const NetworkVideo(url: 'https://media.test/clip.mp4'),
            builder: (_, hidden, video) =>
                TickerMode(enabled: !hidden, child: video!)));
    Future<void> play() async {
      await tester.tap(find.byTooltip('Тоглуулах'));
      await step(tester);
      expect(player.playing[1], isTrue);
    }

    await play();
    go(tester, [...away, ...back]);
    await step(tester);
    expect(player.playing[1], isTrue, reason: 'it goes on after the return');

    await tester.tap(find.byTooltip('Түр зогсоох'));
    await step(tester);
    go(tester, shade);
    await step(tester);
    expect(player.playing[1], isFalse, reason: 'stopped by hand');

    await play();
    covered.value = true; // the author's profile is opened
    await step(tester);
    go(tester, shade);
    await step(tester);
    expect(player.playing[1], isFalse, reason: 'another page is on top');
    covered.value = false;
    await step(tester);

    await play();
    player.streams[1]!.add(VideoEvent(eventType: VideoEventType.completed));
    await step(tester);
    go(tester, shade);
    await step(tester);
    expect(player.playing[1], isFalse, reason: 'it has ended');
    await play();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a video holds the screen while it plays, a call goes on holding',
      (tester) async {
    final screen = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ScreenAwake.channel, (call) async {
      screen.add(call.arguments);
      return null;
    });
    addTearDown(
        () => messenger.setMockMethodCallHandler(ScreenAwake.channel, null));
    const url = 'https://media.test/clip.mp4';
    await show(tester, const NetworkVideo(url: url, autoplay: true));
    expect(screen, [true]);
    ScreenAwake.shared.hold(); // the call
    await tester.tap(find.byTooltip('Түр зогсоох'));
    await step(tester);
    expect(screen, [true]);
    ScreenAwake.shared.release();
    await tester.pump();
    expect(screen, [true, false]);

    // Nobody in particular watches the silent videos of the feed.
    screen.clear();
    await show(
        tester, const NetworkVideo(url: '$url?2', autoplay: true, muted: true));
    expect(player.playing[2], isTrue);
    expect(screen, isEmpty);

    // A reel does, silent or not, but it repeats for ever.
    await show(tester, const StoryVideoView(url: url, loop: true));
    expect(screen, [true]);
    await tester.pump(const Duration(minutes: 10));
    expect(screen, [true, false]);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(screen, [true, false]);
  });

  testWidgets('a streamed video is fetched once it was seen through',
      (tester) async {
    final kept = <String>[];
    native.videoFileCache = (url, key, {required download}) async => null;
    native.videoFileKeep = (url, key) => kept.add('$key $url');
    const source =
        '${AppConstants.backendUrl}/storage/v1/object/sign/posts/owner/clip.mp4';
    for (final video in const [
      native.VideoView(url: source, autoplay: true),
      story_io.StoryVideoView(url: source, loop: true)
    ]) {
      kept.clear();
      await show(tester, video);
      final id = player.created;
      Future<void> at(int seconds) async {
        player.positions[id] = Duration(seconds: seconds);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
      }

      await at(20);
      expect(kept, isEmpty, reason: 'it may be left before the end');
      await at(28);
      await at(2); // it plays again
      await at(28);
      expect(kept, ['posts/owner/clip.mp4 $source']);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }
  });

  testWidgets('a video that failed is tried again, by a tap or by itself',
      (tester) async {
    await show(
        tester,
        const NetworkVideo(
            url: 'https://media.test/clip.mp4', autoplay: true));
    final again = find.byTooltip('Медиа дахин ачаалах');
    Future<void> fail() async {
      player.streams[player.created]!.addError(
          PlatformException(code: 'VideoError', message: 'no free decoder'));
      await step(tester);
      expect(again, findsOneWidget);
    }

    await fail();
    await tester.tap(again);
    await step(tester);
    expect(again, findsNothing);
    expect(player.created, 2);
    expect(player.playing[2], isTrue);

    await fail();
    go(tester, [...away, ...back]); // the camera has given the decoder back
    await step(tester);
    expect(again, findsNothing);
    expect(player.created, 3);
    expect(player.playing[3], isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('the full-screen video stops with a tap, its line is in reach',
      (tester) async {
    GoogleFonts.config.allowRuntimeFetching = false;
    tester.view
      ..physicalSize = const Size(360, 800)
      ..devicePixelRatio = 1
      ..padding = const FakeViewPadding(top: 24, bottom: 48);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            home: FeedViewerScreen(
                posts: [
          Post(
              id: 'p',
              userId: 'u',
              mediaUrl: 'https://media.test/clip.mp4',
              createdAt: DateTime.utc(2026, 12, 27))
        ],
                initialIndex: 0,
                onOpenPost: (_) {},
                onOpenAuthor: (_) {}))));
    await step(tester);
    expect(player.playing[1], isTrue);
    expect(
        tester.getRect(find.byKey(const ValueKey('video-scrubber'))).bottom, 752,
        reason: 'not under the buttons of the phone');
    // A double tap likes, so a single one is known only after a moment.
    Future<void> tap() async {
      await tester.tapAt(const Offset(180, 300));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }

    await tap();
    expect(player.playing[1], isFalse);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    await tap();
    expect(player.playing[1], isTrue);
    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
      'a cached Storage video plays from the device and survives renewal',
      (tester) async {
    final asked = <String>[];
    native.videoFileCache = (url, key, {required download}) async {
      expect(download, isTrue);
      asked.add(key);
      return '/tmp/cached-clip.mp4';
    };
    const source =
        '${AppConstants.backendUrl}/storage/v1/object/sign/posts/owner/clip.mp4';
    await show(tester,
        const native.VideoView(url: '$source?token=first', showControls: true));
    expect(asked, ['posts/owner/clip.mp4']);
    expect(player.created, 1);
    await show(
        tester,
        const native.VideoView(
            url: '$source?token=renewed', showControls: true));
    // A new signature for a file already on the device is not downloaded again.
    expect(player.created, 1);
    expect(asked, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a grid poster never streams a video that is not on the device',
      (tester) async {
    final asked = <String>[];
    native.videoFileCache = (url, key, {required download}) async {
      // A poster only asks for an existing copy; it never downloads.
      expect(download, isFalse);
      asked.add(key);
      return null;
    };
    const source =
        '${AppConstants.backendUrl}/storage/v1/object/sign/posts/owner/old.mov';
    await show(tester,
        const native.VideoView(url: '$source?token=a', posterOnly: true));
    expect(asked, ['posts/owner/old.mov']);
    // No player: streaming the whole file for one frame cost gigabytes.
    expect(player.created, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a grid poster shows the frame from a copy already on the device',
      (tester) async {
    native.videoFileCache =
        (url, key, {required download}) async => '/tmp/cached-old.mp4';
    const source =
        '${AppConstants.backendUrl}/storage/v1/object/sign/posts/owner/old.mov';
    await show(tester,
        const native.VideoView(url: '$source?token=a', posterOnly: true));
    expect(player.created, 1);
    expect(player.sources.single.sourceType, DataSourceType.file);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('the screen stays on while a voice message plays',
      (tester) async {
    final awake = _Awake();
    VoiceMessageTile message(String url) => VoiceMessageTile(
        url: url,
        length: const Duration(seconds: 30),
        isMe: false,
        decoration: const BoxDecoration());
    await tester.pumpWidget(ProviderScope(
        overrides: [
          screenAwakeProvider.overrideWithValue(awake),
          authorizedMediaSignerProvider.overrideWithValue((url) async => url),
        ],
        child: MaterialApp(
            home: Scaffold(
                body: Column(children: [
          message('https://media.test/1.m4a'),
          message('https://media.test/2.m4a'),
        ])))));
    Future<void> play(Finder button) async {
      await tester.tap(button);
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
    }

    await play(find.byTooltip('Дуут мессеж сонсох').first);
    expect(awake.log, ['hold']);
    // The first one gives way to the second.
    await play(find.byTooltip('Дуут мессеж сонсох').last);
    expect(awake.log, ['hold', 'release', 'hold']);
    player.streams[2]!
        .add(VideoEvent(eventType: VideoEventType.completed));
    await tester.pump();
    expect(awake.log, ['hold', 'release', 'hold', 'release']);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(awake.log, hasLength(4));
  });

  testWidgets('tapping the seek bar moves a playing video', (tester) async {
    await show(tester, const NetworkVideo(url: 'https://media.test/clip.mp4'));
    await tester.tap(find.byTooltip('Тоглуулах'));
    await tester.pump();
    final bar = find.byKey(const ValueKey('video-scrubber'));
    expect(bar, findsOneWidget);
    final box = tester.getRect(bar);
    // Three quarters along a 30 s clip.
    await tester.tapAt(Offset(box.left + box.width * 0.75, box.bottom - 3));
    await tester.pump();
    expect(player.seeks[1]!.inMilliseconds, closeTo(22500, 300));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('NetworkVideo keeps an accessible pause button after play',
      (tester) async {
    await show(tester, const NetworkVideo(url: 'https://media.test/clip.mp4'));
    await tester.tap(find.byTooltip('Тоглуулах'));
    await tester.pump();
    expect(player.playing[1], isTrue);
    expect(find.byTooltip('Түр зогсоох').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('Түр зогсоох'));
    await tester.pump();
    expect(player.playing[1], isFalse);
    expect(find.byTooltip('Тоглуулах'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
  for (final paused in [false, true]) {
    testWidgets(
        'signed media renewal preserves position and ${paused ? 'paused' : 'playing'} state',
        (tester) async {
      const source =
          '${AppConstants.backendUrl}/storage/v1/object/sign/posts/owner/clip.mp4';
      final progress = ValueNotifier<double>(0);
      addTearDown(progress.dispose);
      await show(
          tester,
          native.VideoView(
              url: '$source?token=first',
              showControls: true,
              progress: progress));
      await tester.tap(find.byTooltip('Тоглуулах'));
      await tester.pump();
      player.positions[1] = const Duration(seconds: 12);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      if (paused) {
        await tester.tap(find.byTooltip('Түр зогсоох'));
        await tester.pump();
      }
      await show(
          tester,
          native.VideoView(
              url: '$source?token=renewed',
              showControls: true,
              progress: progress));
      expect(player.created, 2);
      expect(player.seeks[2], const Duration(seconds: 12));
      expect(player.playing[2], paused ? isFalse : isTrue);
      expect(progress.value, closeTo(0.4, 0.001));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }
  testWidgets('a Storage reel plays from the device copy, not the network',
      (tester) async {
    final asked = <String>[];
    native.videoFileCache = (url, key, {required download}) async {
      expect(download, isTrue);
      asked.add(key);
      return '/tmp/cached-reel.mp4';
    };
    await show(
        tester,
        const story_io.StoryVideoView(
            url: '${AppConstants.backendUrl}/storage/v1/object/sign/posts/'
                'owner/reel.mp4?token=first'));
    expect(asked, ['posts/owner/reel.mp4']);
    expect(player.created, 1);
    expect(player.sources.single.sourceType, DataSourceType.file);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a reel jumps to the position its seek bar asks for',
      (tester) async {
    final seek = ValueNotifier<double?>(null);
    addTearDown(seek.dispose);
    await show(
        tester, StoryVideoView(url: 'https://media.test/clip.mp4', seek: seek));
    seek.value = 0.5;
    await tester.pump();
    expect(player.seeks[1], const Duration(seconds: 15));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
      'StoryVideo reports initialization timeout and retries a fresh player',
      (tester) async {
    player.initialize = false;
    await show(
        tester, const StoryVideoView(url: 'https://media.test/clip.mp4'));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pump(const Duration(seconds: 16));
    expect(find.text('Видео ачаалж чадсангүй'), findsOneWidget);
    player.initialize = true;
    await tester.tap(find.text('Дахин оролдох'));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(player.created, 2);
    expect(find.text('Видео ачаалж чадсангүй'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
  testWidgets('StoryVideo turns a decoder error into a retry state',
      (tester) async {
    await show(
        tester, const StoryVideoView(url: 'https://media.test/clip.mp4'));
    player.streams[1]!.addError(
        PlatformException(code: 'VideoError', message: 'unsupported codec'));
    for (var i = 0; i < 3; i++) {
      await tester.pump();
    }
    expect(find.text('Видео ачаалж чадсангүй'), findsOneWidget);
    expect(find.text('Дахин оролдох').hitTestable(), findsOneWidget);
    await tester.pumpAndSettle();
    // Stream cancellation completes through the platform event queue.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(player.streams[1]!.isClosed, isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
