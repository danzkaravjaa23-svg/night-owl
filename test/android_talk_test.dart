import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:night_owl_ub/core/services/media_access.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/features/dm/services/chat_attachments.dart';
import 'package:night_owl_ub/features/dm/services/chat_media.dart';
import 'package:night_owl_ub/features/dm/services/chat_pages.dart';
import 'package:night_owl_ub/features/dm/services/gif_search.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_emoji_panel.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_message_parts.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_shared.dart';
import 'package:night_owl_ub/features/dm/widgets/voice_message.dart';

/// A player that is ready at once and makes no sound.
class _Player extends VideoPlayerPlatform {
  Duration length = const Duration(seconds: 30);
  final sounds = <StreamController<VideoEvent>>[];
  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async {
    // With an answer of its own a player is let go under the clock of a test.
    sounds.add(StreamController<VideoEvent>(onCancel: () async {})
      ..add(VideoEvent(
          eventType: VideoEventType.initialized,
          duration: length,
          size: const Size(16, 9))));
    return sounds.length;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) =>
      sounds[playerId - 1].stream;
  @override
  Future<void> dispose(int playerId) async => sounds[playerId - 1].close();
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

/// The picker of a phone before Android 13: it gives back all that was chosen.
class _Gallery extends ImagePickerPlatform {
  final int chosen;
  _Gallery(this.chosen);
  @override
  Future<List<XFile>> getMedia({required MediaOptions options}) async => [
        for (var i = 0; i < chosen; i++)
          XFile.fromData(Uint8List(1), path: '/cache/$i.jpg')
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _Player player;
  setUp(() => VideoPlayerPlatform.instance = player = _Player());

  test('more than ten chosen: ten are taken, and that is said', () async {
    final before = ImagePickerPlatform.instance;
    addTearDown(() => ImagePickerPlatform.instance = before);
    for (final (chosen, told) in [(10, 0), (12, 1)]) {
      ImagePickerPlatform.instance = _Gallery(chosen);
      var times = 0;
      final picks = await const ChatMediaPicker().gallery(onMore: () => times++);
      expect(picks, hasLength(10));
      expect(times, told);
    }
  });

  test('a video too long for the limit is refused before it is made smaller',
      () async {
    const channel = MethodChannel('night_owl/video');
    final asked = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      asked.add(call.method);
      return null; // it did not get smaller
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    for (final (minutes, tooLong) in [(3, true), (2, false)]) {
      player.length = Duration(minutes: minutes);
      await expectLater(
          const ChatMediaPicker().uploadVideo(
              XFile.fromData(Uint8List(0),
                  path: '/cache/film.mp4',
                  length: ChatMediaPicker.maxVideoBytes + 1),
              'me'),
          throwsA(isA<ChatVideoTooLarge>()
              .having((error) => error.tooLong, 'tooLong', tooLong)));
      expect(asked, [if (!tooLong) 'compress']);
    }
  });

  test('the phone says when something else has ended a recording', () async {
    const channel = MethodChannel('night_owl/voice');
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect(await const VoiceRecorder().level(), isNull);
    String kotlin(String name) => File(
            'android/app/src/main/kotlin/com/nightowl/ub/night_owl_ub/$name.kt')
        .readAsStringSync();
    expect(kotlin('VoiceChannel'),
        contains('if (now == null || now.ended) return null'));
    // Music, and a voice message that is played, wait while it rings.
    expect(kotlin('CallSound'), contains('requestAudioFocus'));
  });

  testWidgets(
      'a voice message that met an error is fetched anew, and one that plays '
      'goes on while it is out of sight', (tester) async {
    await tester.pumpWidget(ProviderScope(
        overrides: [
          authorizedMediaSignerProvider.overrideWithValue((url) async => url),
        ],
        child: MaterialApp(
            home: Scaffold(
                body: ListView.builder(
                    itemCount: 40,
                    itemBuilder: (_, index) => index > 0
                        ? SizedBox(height: 100, child: Text('$index'))
                        : const Align(
                            child: VoiceMessageTile(
                                url: 'https://media.test/1.m4a',
                                length: Duration(seconds: 30),
                                isMe: false,
                                decoration: BoxDecoration())))))));
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
    }

    final play = find.byTooltip('Дуут мессеж сонсох');
    await tester.tap(play);
    await settle();
    expect(play, findsNothing);
    player.sounds.single.addError(
        PlatformException(code: 'VideoError', message: 'the signal is gone'));
    await settle();
    expect(play, findsOneWidget);
    expect(find.text('Дуут мессежийг тоглуулж чадсангүй'), findsOneWidget);
    await tester.tap(play);
    await settle();
    expect(player.sounds, hasLength(2));
    expect(play, findsNothing);

    await tester.drag(find.byType(ListView), const Offset(0, -2500));
    await settle();
    expect(find.byType(VoiceMessageTile), findsNothing);
    expect(
        find.byType(VoiceMessageTile, skipOffstage: false), findsOneWidget);
    expect(player.sounds.last.isClosed, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(player.sounds.last.isClosed, isTrue);
  });

  testWidgets('large text cuts no reaction, no emoji and no tab',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    Future<void> show(Widget page) async {
      await tester.pumpWidget(ProviderScope(
          key: UniqueKey(),
          overrides: [gifKeyProvider.overrideWith((_) async => 'k' * 32)],
          child: MaterialApp(theme: AppTheme.dark, home: page)));
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
    }

    void whole(String words) {
      final text = tester.renderObject<RenderParagraph>(find.text(words));
      expect(text.textSize.width, lessThanOrEqualTo(text.size.width),
          reason: words);
      expect(text.textSize.height, lessThanOrEqualTo(text.size.height),
          reason: words);
    }

    await show(Scaffold(body: ReactionChoices(mine: null, onPick: (_) {})));
    await show(Scaffold(
        body: ChatEmojiPanel(onEmoji: (_) {}, onSticker: (_) {})));
    for (final words in ['Emoji', 'Sticker', 'Owl', 'GIF', '😀']) {
      whole(words);
    }
    await show(ChatSharedPage(
        load: ({required media, before}) => Completer<List<ChatRow>>().future));
    whole('Зураг, бичлэг');
    whole('Файл, холбоос');
    await tester.pumpWidget(const SizedBox());
  });
}
