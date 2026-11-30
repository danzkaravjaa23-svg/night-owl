import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/constants/story_music.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every bundled track is a real AAC asset in the app bundle', () async {
    expect(kStorySongs, isNotEmpty);
    for (final song in kStorySongs) {
      expect(song.isBundled, isTrue, reason: song.title);
      expect(song.artist, kNightOwlMusicArtist);
      final data =
          await rootBundle.load(song.url.substring(kBundledAudioPrefix.length));
      final header = String.fromCharCodes(data.buffer.asUint8List(4, 8));
      expect(header, 'ftypM4A ', reason: '${song.title} is an AAC .m4a');
      expect(data.lengthInBytes, inInclusiveRange(50 * 1024, 600 * 1024));
    }
  });

  test('titles are unique so a story maps back to exactly one track', () {
    final titles = kStorySongs.map((s) => s.title).toSet();
    expect(titles.length, kStorySongs.length);
  });

  test('a story plays its own uploaded music first, else the bundled track',
      () {
    final song = kStorySongs.first;
    expect(
        storyMusicSource(
            musicUrl:
                'https://x.supabase.co/storage/v1/object/public/stories/a.m4a',
            musicTitle: song.title,
            musicArtist: song.artist),
        'https://x.supabase.co/storage/v1/object/public/stories/a.m4a');
    expect(storyMusicSource(musicTitle: song.title, musicArtist: song.artist),
        song.url);
    expect(
        storyMusicSource(
            musicUrl: '', musicTitle: song.title, musicArtist: song.artist),
        song.url);
  });

  test('only Night Owl credited titles resolve to bundled audio', () {
    final song = kStorySongs.first;
    expect(
        storyMusicSource(musicTitle: song.title, musicArtist: 'Someone else'),
        isNull);
    expect(
        storyMusicSource(
            musicTitle: 'Unknown', musicArtist: kNightOwlMusicArtist),
        isNull);
    expect(storyMusicSource(), isNull);
  });
}
