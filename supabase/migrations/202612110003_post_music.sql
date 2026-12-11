-- Music on a post (tester request 2026-12-11: "add music to the post I am
-- posting, with songs to choose from"). Like story music, a post names one
-- of the app's own tracks (original instrumentals made by
-- scripts/generate_story_music.py, see docs/app-store/MEDIA_RIGHTS.md);
-- nothing is uploaded and every phone plays the copy inside its own app.
--
-- Only the app's tracks are accepted, so the title cannot carry other text
-- past the content screening. Adding a track to the app means adding its
-- title here in the same release.
alter table public.posts
  add column if not exists music_title text,
  add column if not exists music_artist text;

alter table public.posts drop constraint if exists posts_music_bundled;
alter table public.posts add constraint posts_music_bundled check (
  (music_title is null and music_artist is null)
  or (music_artist = 'Night Owl' and music_title in (
    'Шөнийн гудамж', 'Неон судал', 'Сарны гэрэл', 'Диско шар шувуу',
    'Хотын гэрэл', 'Гүн шөнө', 'Зөөлөн бороо', 'Хотын хэмнэл', 'Үүр цайх',
    'Бүжгийн талбай'))
);
