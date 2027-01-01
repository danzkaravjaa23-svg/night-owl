import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/constants/story_music.dart';
import 'package:night_owl_ub/core/utils/web_audio.dart';
import 'package:night_owl_ub/features/feed/screens/story_viewer_screen.dart';
import 'package:night_owl_ub/features/feed/widgets/story_overlays.dart'
    show StoryMusicLabel;
import 'package:night_owl_ub/features/feed/widgets/story_video.dart';
import 'package:night_owl_ub/models/story.dart';
import 'package:night_owl_ub/models/user_profile.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Stands in for the native player. For each player it keeps the source, the
/// volume it has now and the volume it had when playback started.
class _SoundPlatform extends VideoPlayerPlatform {
  final _streams = <int, StreamController<VideoEvent>>{};
  final sources = <int, DataSource>{};
  final volume = <int, double>{};
  final startVolume = <int, double>{};
  final playing = <int, bool>{};
  int _nextId = 0;

  /// How long everything is, and what a player waits for before it is ready.
  Duration length = const Duration(seconds: 30);
  Completer<void>? loading;

  /// Where every player is.
  Duration position = Duration.zero;

  /// Players created for a bundled track, oldest first.
  List<int> get tracks => [
        for (final entry in sources.entries)
          if (entry.value.asset != null) entry.key
      ];

  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async {
    final id = ++_nextId;
    sources[id] = dataSource;
    final events = _streams[id] = StreamController<VideoEvent>();
    void ready() => events.add(VideoEvent(
        eventType: VideoEventType.initialized,
        duration: length,
        size: const Size(360, 640)));
    loading == null
        ? ready()
        : unawaited(loading!.future.then((_) => ready()));
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _streams[playerId]!.stream;
  @override
  Future<void> dispose(int playerId) async {
    await _streams[playerId]!.close();
  }

  @override
  Future<void> play(int playerId) async {
    playing[playerId] = true;
    startVolume.putIfAbsent(playerId, () => volume[playerId]!);
  }

  @override
  Future<void> pause(int playerId) async => playing[playerId] = false;
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async =>
      this.volume[playerId] = volume;
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async =>
      this.position = position;
  @override
  Future<Duration> getPosition(int playerId) async => position;
  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const SizedBox.expand();
}

Story _story(String id, {bool video = false, StorySong? song}) => Story(
    id: id,
    userId: 'author',
    mediaUrl: 'https://media.test/$id.${video ? 'mp4' : 'jpg'}',
    mediaType: video ? 'video' : 'image',
    duration: 15,
    expiresAt: DateTime.now().add(const Duration(hours: 20)),
    createdAt: DateTime.now().subtract(const Duration(minutes: 5)),
    musicTitle: song?.title,
    musicArtist: song?.artist);

String _asset(StorySong song) => song.url.substring(kBundledAudioPrefix.length);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _SoundPlatform player;
  late VideoPlayerPlatform previous;

  /// A call covers the app, the way CallLayer does it.
  late ValueNotifier<bool> call;

  setUp(() async {
    call = ValueNotifier(false);
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = player = _SoundPlatform();
    await Supabase.initialize(
        url: 'https://example.test',
        anonKey: 'test-only-key',
        debug: false,
        httpClient: MockClient((request) async => http.Response('[]', 200,
            headers: {'content-type': 'application/json'}, request: request)),
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()));
  });
  tearDown(() async {
    VideoPlayerPlatform.instance = previous;
    await Supabase.instance.dispose();
  });

  // The viewer animates for as long as it is open, so step instead of settle.
  Future<void> step(WidgetTester tester) async {
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester, List<Story> stories) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() async {
      // Let the players release before the binding checks for stray timers.
      await tester.pumpWidget(const SizedBox());
      await step(tester);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            builder: (_, app) => ValueListenableBuilder<bool>(
                valueListenable: call,
                child: app,
                builder: (_, covered, child) => Offstage(
                    offstage: covered,
                    child: TickerMode(enabled: !covered, child: child!))),
            home: StoryViewerScreen(rings: [
      StoryRing(
          userId: 'author',
          author: UserProfile(id: 'author', username: 'night_owl'),
          stories: stories)
    ]))));
    await step(tester);
  }

  // The viewer also listens for double taps, which delays a single tap.
  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await step(tester);
  }

  double progress(WidgetTester tester) => tester
      .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
      .widthFactor!;

  final soundOn = find.byIcon(Icons.volume_up_rounded);
  final soundOff = find.byIcon(Icons.volume_off_rounded);

  testWidgets('a video story starts with its sound on in the app',
      (tester) async {
    await open(tester, [_story('clip', video: true)]);
    final video = tester.widget<StoryVideoView>(find.byType(StoryVideoView));
    expect(video.muted!.value, isFalse);
    expect(soundOn, findsOneWidget);
    expect(soundOff, findsNothing);

    await tap(tester, soundOn);
    expect(video.muted!.value, isTrue);
    expect(soundOff, findsOneWidget);

    await tap(tester, soundOff);
    expect(video.muted!.value, isFalse);
    expect(soundOn, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the bar of a video goes as far as the video, and no further',
      (tester) async {
    player
      ..length = const Duration(seconds: 20)
      ..loading = Completer<void>();
    await open(tester, [_story('clip', video: true), _story('next')]);
    await tester.pump(const Duration(seconds: 6));
    expect(progress(tester), 0);
    player.loading!.complete();
    await step(tester);
    player.position = const Duration(seconds: 4);
    await step(tester);
    expect(progress(tester), closeTo(0.2, 0.01));
    // The line is slow: it stands still for longer than all of it takes.
    await tester.pump(const Duration(seconds: 30));
    await step(tester);
    expect(progress(tester), closeTo(0.2, 0.01));
    expect(find.byType(StoryVideoView), findsOneWidget);

    // On the left of the first story: from its beginning.
    await tester.tapAt(const Offset(40, 420));
    await step(tester);
    expect(player.position, Duration.zero);
    expect(progress(tester), closeTo(0, 0.01));

    // Its own end leads on.
    player.position = player.length;
    player._streams[1]!.add(VideoEvent(eventType: VideoEventType.completed));
    await step(tester);
    expect(find.byType(StoryVideoView), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a video that breaks off does not hold up the next story',
      (tester) async {
    player.length = const Duration(seconds: 20);
    await open(tester, [_story('clip', video: true), _story('next')]);
    player.position = const Duration(seconds: 4);
    await step(tester);
    player._streams[1]!.addError(
        PlatformException(code: 'VideoError', message: 'connection lost'));
    await step(tester);
    expect(find.text('Видео ачаалж чадсангүй'), findsOneWidget);
    await tester.pump(const Duration(seconds: 14));
    expect(find.text('Видео ачаалж чадсангүй'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await step(tester);
    expect(find.text('Видео ачаалж чадсангүй'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the name of the song stands clear of larger text',
      (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await open(tester, [_story('photo', song: kStorySongs.first)]);
    expect(
        tester.getRect(find.byType(StoryMusicLabel)).top,
        greaterThanOrEqualTo(
            tester.getRect(find.byKey(const ValueKey('story-time'))).bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a call silences the story; after it only a running one goes on',
      (tester) async {
    await open(tester, [_story('photo', song: kStorySongs.first)]);
    final track = player.tracks.single;
    expect(player.playing[track], isTrue);
    call.value = true;
    await step(tester);
    expect(player.playing[track], isFalse);
    call.value = false;
    await step(tester);
    expect(player.playing[track], isTrue);

    await tester.tapAt(const Offset(195, 420)); // held by the person
    await step(tester);
    call.value = true;
    await step(tester);
    call.value = false;
    await step(tester);
    expect(player.playing[track], isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a photo story with music has a speaker that mutes the track',
      (tester) async {
    final song = kStorySongs.first;
    await open(tester, [_story('photo', song: song)]);
    expect(find.byType(StoryVideoView), findsNothing);
    final track = player.tracks.single;
    expect(player.sources[track]!.asset, _asset(song));
    expect(player.startVolume[track], 1.0);
    expect(soundOn, findsOneWidget);

    await tap(tester, soundOn);
    expect(player.volume[track], 0.0);
    expect(soundOff, findsOneWidget);
    expect(soundOn, findsNothing);

    await tap(tester, soundOff);
    expect(player.volume[track], 1.0);
    expect(soundOn, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'the speaker and the close button have names, the speaker a 44 px '
      'target', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester, [_story('clip', video: true)]);
    expect(tester.getSize(find.byKey(const ValueKey('story-sound'))),
        const Size(44, 44));
    expect(find.bySemanticsLabel('Дуу хаах'), findsOneWidget);
    expect(find.bySemanticsLabel('Хаах'), findsOneWidget);

    await tap(tester, soundOn);
    expect(find.bySemanticsLabel('Дуу асаах'), findsOneWidget);
    expect(find.bySemanticsLabel('Дуу хаах'), findsNothing);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('a photo story without music has no speaker', (tester) async {
    await open(tester, [_story('photo')]);
    expect(player.tracks, isEmpty);
    expect(soundOn, findsNothing);
    expect(soundOff, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the track of the next story starts muted once the user mutes',
      (tester) async {
    await open(tester, [
      _story('first', song: kStorySongs[0]),
      _story('second', song: kStorySongs[1]),
    ]);
    await tap(tester, soundOn);

    // Right third of the screen: next story.
    await tester.tapAt(const Offset(360, 420));
    await step(tester);

    expect(player.tracks, hasLength(2));
    final next = player.tracks.last;
    expect(player.sources[next]!.asset, _asset(kStorySongs[1]));
    expect(player.startVolume[next], 0.0);
    expect(player.volume[next], 0.0);
    expect(soundOff, findsOneWidget);

    await tap(tester, soundOff);
    expect(player.volume[next], 1.0);
    expect(tester.takeException(), isNull);
  });

  group('WebAudio.setMuted', () {
    const track = 'asset:assets/music/night_street.m4a';

    testWidgets('a track started while muted is silent until unmuted',
        (tester) async {
      final audio = WebAudio()..setMuted(true);
      audio.play(track, volume: 0.6);
      await tester.pump();
      final id = player.tracks.single;
      expect(player.startVolume[id], 0.0);

      audio.setMuted(false);
      await tester.pump();
      expect(player.volume[id], 0.6);

      audio.setMuted(true);
      await tester.pump();
      expect(player.volume[id], 0.0);

      audio.dispose();
      await tester.pump();
    });

    testWidgets('muting before the track is ready still starts it silent',
        (tester) async {
      final audio = WebAudio()..play(track);
      // Not initialised yet: there is no player to turn down.
      audio.setMuted(true);
      await tester.pump();
      expect(player.startVolume[player.tracks.single], 0.0);

      audio.dispose();
      await tester.pump();
    });

    testWidgets('mute outlives stop, so the next track respects it',
        (tester) async {
      final audio = WebAudio()..play(track);
      await tester.pump();
      expect(player.startVolume[player.tracks.single], 1.0);
      audio.setMuted(true);
      await tester.pump();
      audio.stop();
      audio.play('asset:assets/music/neon_line.m4a');
      await tester.pump();
      expect(player.tracks, hasLength(2));
      expect(player.volume[player.tracks.first], 0.0);
      expect(player.startVolume[player.tracks.last], 0.0);

      audio.dispose();
      await tester.pump();
    });
  });
}
