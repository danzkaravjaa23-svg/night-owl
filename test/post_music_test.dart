import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/constants/story_music.dart';
import 'package:night_owl_ub/features/post/widgets/post_music.dart';
import 'package:night_owl_ub/models/post.dart';

Post _post({String? title, String? artist}) => Post.fromJson({
      'id': 'p1',
      'user_id': 'u1',
      'media_url': 'https://media.test/p1_0.jpg',
      'media_type': 'image',
      'created_at': '2026-12-11T04:00:00Z',
      if (title != null) 'music_title': title,
      if (artist != null) 'music_artist': artist,
    });

void main() {
  test('a post names one of the app\'s tracks, or none', () {
    final song = postSong(_post(title: 'Үүр цайх', artist: 'Night Owl'));
    expect(song?.url, 'asset:assets/music/sunrise.m4a');
    expect(postSong(_post()), isNull);
    // Not a track of this app: nothing to play.
    expect(
        postSong(_post(title: 'Somebody else', artist: 'Night Owl')), isNull);
    expect(postSong(_post(title: 'Үүр цайх', artist: 'Other')), isNull);
  });

  test('every post track is bundled and accepted by the server', () {
    // The titles in 202612110003_post_music.sql.
    const server = {
      'Шөнийн гудамж',
      'Неон судал',
      'Сарны гэрэл',
      'Диско шар шувуу',
      'Хотын гэрэл',
      'Гүн шөнө',
      'Зөөлөн бороо',
      'Хотын хэмнэл',
      'Үүр цайх',
      'Бүжгийн талбай',
    };
    expect(kPostSongs.map((song) => song.title).toSet(), server);
    expect(kPostSongs.every((song) => song.isBundled), isTrue);
    expect(kPostSongs.every((song) => song.artist == kNightOwlMusicArtist),
        isTrue);
  });

  testWidgets('music plays only while the post is on screen with sound on',
      (tester) async {
    final song = kPostSongs.first;
    final muted = ValueNotifier<bool>(true);
    addTearDown(muted.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ListView(children: [
      ValueListenableBuilder<bool>(
          valueListenable: muted,
          builder: (_, value, __) => PostMusic(
              song: song,
              muted: value,
              child: const SizedBox(height: 400, child: Text('Photo')))),
      const SizedBox(height: 2000, child: Text('Next posts')),
    ]))));
    await tester.pump();
    final player = PostMusicPlayer.instance;
    expect(player.playing, isNull, reason: 'the feed starts without sound');

    muted.value = false;
    await tester.pump();
    await tester.pump();
    expect(player.playing, song.url);

    // Scrolled away: silent again.
    await tester.drag(find.byType(ListView), const Offset(0, -900));
    await tester.pump();
    expect(player.playing, isNull);
    await tester.drag(find.byType(ListView), const Offset(0, 900));
    await tester.pump();
    await tester.pump();
    expect(player.playing, song.url);

    // Leaving the screen stops it.
    await tester.pumpWidget(const SizedBox());
    expect(player.playing, isNull);
  });

  testWidgets('the label names the track and can switch the sound',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: PostMusicLabel(song: kPostSongs[4], onTap: () => taps++))));
    expect(find.text('Хотын гэрэл · Night Owl'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('post-music-label')));
    expect(taps, 1);
  });
}
