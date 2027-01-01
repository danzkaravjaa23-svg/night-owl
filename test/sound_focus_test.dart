import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/services/sound_focus.dart';
import 'package:night_owl_ub/core/utils/web_audio.dart';
import 'package:night_owl_ub/core/widgets/video_view_io.dart';
import 'package:night_owl_ub/features/feed/widgets/story_video_io.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// One player that is ready at once and remembers its volume.
class _Player extends VideoPlayerPlatform {
  final _events = StreamController<VideoEvent>();
  double volume = 1;
  bool playing = false;
  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async {
    _events.add(VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 30),
        size: const Size(1, 1)));
    return 1;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events.stream;
  @override
  Future<void> dispose(int playerId) async {}
  @override
  Future<void> play(int playerId) async => playing = true;
  @override
  Future<void> pause(int playerId) async => playing = false;
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async =>
      this.volume = volume;
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;
  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const SizedBox.expand();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> asked;
  late bool ours;

  /// What Android says: somebody else has the sound, or it is ours again.
  Future<void> phone(bool silent) => messenger.handlePlatformMessage(
      SoundFocus.channel.name,
      const StandardMethodCodec()
          .encodeMethodCall(MethodCall('silent', silent)),
      null);

  setUp(() {
    asked = [];
    ours = true;
    messenger.setMockMethodCallHandler(SoundFocus.channel, (call) async {
      asked.add(call.method);
      return call.method == 'ask' ? ours : null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(SoundFocus.channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('a call that rings takes the sound, and gives it back', () async {
    final reel = Object(), song = Object();
    SoundFocus.heard(reel, true);
    SoundFocus.heard(reel, true);
    await pumpEventQueue();
    expect(asked, ['ask']);
    expect(SoundFocus.silenced.value, isFalse);
    await phone(true);
    expect(SoundFocus.silenced.value, isTrue);
    await phone(false);
    expect(SoundFocus.silenced.value, isFalse);
    // The video under a song ends: the song is still heard.
    SoundFocus.heard(song, true);
    SoundFocus.heard(reel, false);
    await pumpEventQueue();
    expect(asked, isNot(contains('leave')));
    await phone(true);
    SoundFocus.heard(song, false);
    await pumpEventQueue();
    expect(asked.last, 'leave');
    expect(SoundFocus.silenced.value, isFalse, reason: 'for the next one');
  });

  test('during a phone call a video begins without sound', () async {
    ours = false;
    final reel = Object();
    SoundFocus.heard(reel, true);
    await pumpEventQueue();
    expect(SoundFocus.silenced.value, isTrue);
    SoundFocus.heard(reel, false);
  });

  test('an iPhone sees to it itself', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final reel = Object();
    SoundFocus.heard(reel, true);
    SoundFocus.heard(reel, false);
    await pumpEventQueue();
    expect(asked, isEmpty);
    expect(SoundFocus.mix(false), isFalse);
    debugDefaultTargetPlatformOverride = null;
    expect(SoundFocus.mix(false), isTrue);
  });

  const clip = 'https://media.test/clip.mp4';
  for (final MapEntry(key: name, value: video) in {
    'of a post': const VideoView(url: clip, autoplay: true),
    'of a reel or a story':
        StoryVideoView(url: clip, height: 300, muted: ValueNotifier(false)),
  }.entries) {
    testWidgets('a video $name is silent while the sound is somebody else\'s',
        (tester) async {
      final previous = VideoPlayerPlatform.instance;
      final player = _Player();
      VideoPlayerPlatform.instance = player;
      addTearDown(() => VideoPlayerPlatform.instance = previous);
      Future<void> settle() async {
        for (var i = 0; i < 5; i++) {
          await tester.pump();
        }
      }

      await tester.pumpWidget(MaterialApp(home: video));
      await settle();
      expect(player.playing, isTrue);
      expect(player.volume, 1);
      expect(asked, ['ask']);
      await phone(true);
      await settle();
      expect(player.volume, 0);
      expect(player.playing, isTrue);
      await phone(false);
      await settle();
      expect(player.volume, 1);
      await tester.pumpWidget(const SizedBox());
      await settle();
      expect(asked.last, 'leave', reason: 'somebody\'s music goes on');
    });
  }

  test('a song is silent while the sound is somebody else\'s', () async {
    final previous = VideoPlayerPlatform.instance;
    final player = _Player();
    VideoPlayerPlatform.instance = player;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    final audio = WebAudio()..play('https://media.test/song.m4a', volume: .6);
    await pumpEventQueue();
    expect(player.playing, isTrue);
    expect(player.volume, .6);
    expect(asked, ['ask']);
    await phone(true);
    await pumpEventQueue();
    expect(player.volume, 0);
    expect(player.playing, isTrue, reason: 'a story keeps its time');
    await phone(false);
    await pumpEventQueue();
    expect(player.volume, .6);
    audio.setMuted(true);
    await pumpEventQueue();
    expect(asked.last, 'leave', reason: 'nobody hears it');
    audio.setMuted(false);
    audio.dispose();
    await pumpEventQueue();
    expect(asked.last, 'leave');
  });
}
