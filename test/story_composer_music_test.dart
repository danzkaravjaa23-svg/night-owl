import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:night_owl_ub/core/constants/story_music.dart';
import 'package:night_owl_ub/core/theme/app_fonts.dart';
import 'package:night_owl_ub/features/discovery/services/discovery_service.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feed/screens/create_story_screen.dart';
import 'package:night_owl_ub/features/feed/widgets/story_overlays.dart';
import 'package:night_owl_ub/features/profile/services/people_service.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _owner = '10000000-0000-0000-0000-000000000001';
const _venue = '10000000-0000-0000-0000-000000000002';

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

/// Stands in for the native player the track preview runs on.
class _PreviewPlatform extends VideoPlayerPlatform {
  final _streams = <int, StreamController<VideoEvent>>{};
  final assets = <String?>[];
  int _nextId = 0;

  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async {
    assets.add(dataSource.asset);
    final id = ++_nextId;
    _streams[id] = StreamController<VideoEvent>()
      ..add(VideoEvent(
          eventType: VideoEventType.initialized,
          duration: const Duration(seconds: 30),
          size: Size.zero));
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
}

class _People extends PeopleService {
  static const _rows = [
    {'id': 'uyanga-id', 'username': 'uyangaa'},
    {'id': 'bat-id', 'username': 'bat'},
  ];
  @override
  Future<List<PersonRow>> following(String me, {int limit = 100}) async =>
      _rows;
  @override
  Future<List<PersonRow>> search(String query, String me,
          {int limit = 30}) async =>
      _rows;
  @override
  Future<List<PersonRow>> named(Iterable<String> usernames) async => [
        for (final row in _rows)
          if (usernames.contains(row['username'])) row
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppFonts.configure();
  final png =
      Uint8List.fromList(image.encodePng(image.Image(width: 8, height: 8)));
  final song = kStorySongs.first;
  const musicPicker = ValueKey('story-music-picker');

  group('story row media and music columns', () {
    test('a photo with a bundled track names it and stays up 15 seconds', () {
      expect(
          storyMediaFields(
              video: false,
              videoSeconds: 5,
              songUrl: song.url,
              songTitle: song.title,
              songArtist: song.artist),
          {
            'media_type': 'image',
            'duration': 15,
            'music_title': song.title,
            'music_artist': song.artist,
          });
    });

    test('a photo without a track keeps the 5 second default', () {
      expect(storyMediaFields(video: false, videoSeconds: 42),
          {'media_type': 'image', 'duration': 5});
    });

    test('a video never carries a track picked for an earlier photo', () {
      expect(
          storyMediaFields(
              video: true,
              videoSeconds: 42,
              songUrl: song.url,
              songTitle: song.title,
              songArtist: song.artist),
          {'media_type': 'video', 'duration': 42});
    });

    test('only music stored outside the app bundle is sent as music_url', () {
      const uploaded =
          'https://x.supabase.co/storage/v1/object/public/stories/a.m4a';
      expect(
          storyMediaFields(
              video: false,
              videoSeconds: 5,
              songUrl: uploaded,
              songTitle: 'Own track',
              songArtist: 'Someone'),
          {
            'media_type': 'image',
            'duration': 15,
            'music_url': uploaded,
            'music_title': 'Own track',
            'music_artist': 'Someone',
          });
    });
  });

  group('story composer music control', () {
    late _Publisher publisher;
    late _PreviewPlatform player;
    setUp(() => publisher = _Publisher());

    Future<List<JsonRow>> venues(
            {required String query,
            required int offset,
            required int limit}) async =>
        [
          {'ref': _venue, 'venue_id': _venue, 'name': 'Community газар'}
        ];

    Future<void> openPhotoEditor(WidgetTester tester,
        {bool settle = true}) async {
      final previous = VideoPlayerPlatform.instance;
      VideoPlayerPlatform.instance = player = _PreviewPlatform();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        VideoPlayerPlatform.instance = previous;
      });
      await tester.pumpWidget(ProviderScope(
          overrides: [
            sessionUserIdProvider.overrideWith((ref) => 'me'),
            peopleServiceProvider.overrideWithValue(_People()),
          ],
          child: MaterialApp(
              home: CreateStoryScreen(
                  publicationService: publisher,
                  imagePicker: () async => png,
                  venueLoader: venues))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Зургийн сан'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      settle ? await tester.pumpAndSettle() : await tester.pump();
    }

    for (final off in [false, true]) {
      testWidgets(
          'the names of the tools can be read, the phone\'s animations '
          '${off ? 'off' : 'on'}', (tester) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(disableAnimations: off);
        addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
        await openPhotoEditor(tester, settle: false);
        await tester.pump(const Duration(seconds: 2));
        expect(find.text('Текст'), findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(find.text('Текст'), findsNothing);
      });
    }

    Future<void> pickTrack(WidgetTester tester, String title) async {
      await tester.tap(find.byTooltip('Хөгжим'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(title).last);
      await tester.pumpAndSettle();
    }

    Future<void> share(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('story-share')));
      await tester.pumpAndSettle();
    }

    Finder onMusicPicker(String label) => find.descendant(
        of: find.byKey(musicPicker), matching: find.text(label));

    testWidgets('a picked bundled track is saved by title and artist',
        (tester) async {
      await openPhotoEditor(tester);
      expect(find.byKey(musicPicker), findsNothing);

      await pickTrack(tester, song.title);
      expect(onMusicPicker(song.title), findsOneWidget);
      // The preview plays the copy bundled with the app.
      expect(player.assets, [song.url.substring(kBundledAudioPrefix.length)]);

      await share(tester);
      final row = publisher.rows.single;
      expect(row['media_type'], 'image');
      expect(row['music_title'], song.title);
      expect(row['music_artist'], kNightOwlMusicArtist);
      expect(row.containsKey('music_url'), isFalse);
      expect(row['duration'], 15);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the label of the track stands where the story shows it',
        (tester) async {
      await openPhotoEditor(tester);
      await pickTrack(tester, song.title);
      final label = find.descendant(
          of: find.byType(StoryMusicLabel),
          matching: find.textContaining(song.title));
      final at = tester.getTopLeft(label);
      expect(at.dx, lessThan(60));
      expect(at.dy, inInclusiveRange(66, 100));
      // It cannot be put anywhere else: that would not be kept.
      await tester.drag(label, const Offset(120, 200));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(label), at);
      expect(tester.takeException(), isNull);
    });

    testWidgets('people are tagged by the button and by an @name in the words',
        (tester) async {
      await openPhotoEditor(tester);
      await tester.tap(find.byKey(const ValueKey('story-tag-people')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mention-uyanga-id')));
      await tester.pumpAndSettle();
      expect(find.text('uyangaa'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.text_fields_rounded));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Өнөөдөр @bat @nobody');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Болсон'));
      await tester.pumpAndSettle();
      expect(find.text('bat'), findsOneWidget);

      // Taking the words away leaves who is tagged (and nothing to draw).
      await tester.tap(find.byIcon(Icons.text_fields_rounded));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '');
      await tester.tap(find.text('Болсон'));
      await tester.pumpAndSettle();
      await share(tester);
      expect(publisher.rows.single['mentions'], ['uyanga-id', 'bat-id']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a photo without music keeps 5 seconds and no music columns',
        (tester) async {
      await openPhotoEditor(tester);
      await share(tester);
      final row = publisher.rows.single;
      expect(row['duration'], 5);
      expect(row.keys.where((key) => key.startsWith('music_')), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('removing the track restores the label and the plain row',
        (tester) async {
      await openPhotoEditor(tester);
      await pickTrack(tester, song.title);
      await pickTrack(tester, 'Хасах');
      expect(find.byKey(musicPicker), findsNothing);

      await share(tester);
      final row = publisher.rows.single;
      expect(row['duration'], 5);
      expect(row.keys.where((key) => key.startsWith('music_')), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the bottom panel fits a 320x568 phone with every row shown',
        (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await openPhotoEditor(tester);
      expect(tester.takeException(), isNull);

      // Longest title, a venue with its remove button, and the filter strip.
      final longest = kStorySongs
          .reduce((a, b) => a.title.length >= b.title.length ? a : b);
      await pickTrack(tester, longest.title);
      await tester.tap(find.byKey(const ValueKey('story-location-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Community газар'));
      await tester.pumpAndSettle();
      // The tools scroll on a phone this short.
      await tester.ensureVisible(find.byIcon(Icons.auto_awesome_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.auto_awesome_rounded));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final music = tester.getRect(find.byKey(musicPicker));
      final remove = tester.getRect(find.byTooltip('Байршлыг хасах'));
      expect(remove.right, lessThanOrEqualTo(320 - 14));
      expect(music.right, lessThanOrEqualTo(320 - 14));
      // To everybody, to close friends, to whom the arrow asks: in one row
      // under what was chosen.
      final [all, friends, ask] = [
        for (final key in ['story-share', 'story-share-friends', 'story-audience'])
          tester.getRect(find.byKey(ValueKey(key)))
      ];
      expect(all.top, greaterThanOrEqualTo(music.bottom));
      expect(all.left, greaterThanOrEqualTo(14));
      expect(friends.left, greaterThan(all.right));
      expect(ask.left, greaterThan(friends.right));
      expect(ask.right, lessThanOrEqualTo(320 - 14));
      expect(all.bottom, lessThanOrEqualTo(568));
      expect(tester.getRect(find.text('Original')).top, greaterThan(0));
    });
  });
}
