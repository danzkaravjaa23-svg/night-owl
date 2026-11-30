/// Curated story music. Add tracks only after their reuse rights and accurate
/// title/artist attribution have been recorded in docs/app-store/MEDIA_RIGHTS.md.
class StorySong {
  final String title;
  final String artist;

  /// Playable source: `asset:<bundled asset path>` for tracks shipped in the
  /// app, otherwise an https URL.
  final String url;
  const StorySong(this.title, this.artist, this.url);

  /// Bundled tracks are not uploaded: a story stores only their title and
  /// artist (the server accepts no external `music_url`), and every viewer
  /// plays the copy inside its own app.
  bool get isBundled => url.startsWith(kBundledAudioPrefix);
}

const String kBundledAudioPrefix = 'asset:';
const String kNightOwlMusicArtist = 'Night Owl';

/// Original instrumentals synthesized for Night Owl by
/// scripts/generate_story_music.py (no samples or third-party recordings).
const List<StorySong> kStorySongs = [
  StorySong('Шөнийн гудамж', kNightOwlMusicArtist,
      'asset:assets/music/night_street.m4a'),
  StorySong(
      'Неон судал', kNightOwlMusicArtist, 'asset:assets/music/neon_line.m4a'),
  StorySong(
      'Сарны гэрэл', kNightOwlMusicArtist, 'asset:assets/music/moonlight.m4a'),
  StorySong('Диско шар шувуу', kNightOwlMusicArtist,
      'asset:assets/music/disco_owl.m4a'),
];

/// The bundled track a story names, if any.
StorySong? bundledStorySong(String? title, String? artist) {
  if (title == null || artist != kNightOwlMusicArtist) return null;
  for (final song in kStorySongs) {
    if (song.isBundled && song.title == title) return song;
  }
  return null;
}

/// What a story should play: its own uploaded music, else a bundled track.
String? storyMusicSource(
    {String? musicUrl, String? musicTitle, String? musicArtist}) {
  if (musicUrl != null && musicUrl.isNotEmpty) return musicUrl;
  return bundledStorySong(musicTitle, musicArtist)?.url;
}
