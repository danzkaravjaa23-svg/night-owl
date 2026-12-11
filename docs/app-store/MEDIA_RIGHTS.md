# Media rights release record

Audit date: 2026-11-03. This is a release evidence checklist, not a legal determination.

## Story music catalogue

The previous ten demo songs linked SoundHelix files while showing invented song/artist labels. Those catalogue entries are removed from the submission candidate. Both the official audio-examples page and homepage returned errors during this audit; third-party descriptions alone are not adequate release evidence. No licence approval is claimed. Story photos and user-owned video audio still work. Existing stories are not rewritten by this source change.

Before restoring a curated track, record the real title, artist, source URL, licence/version, dated proof permitting the app's particular playback/sharing use, and the required on-screen credit. Content review must also consider music and metadata, not only the image.

Primary source attempted: https://www.soundhelix.com/audio-examples

### Original Night Owl tracks (build 7, 2026-11-30)

Four instrumentals are bundled with the app: "Шөнийн гудамж", "Неон судал",
"Сарны гэрэл" and "Диско шар шувуу", credited as "Night Owl". They are
synthesized from scratch by `scripts/generate_story_music.py` (sine/noise
oscillators and envelopes written in this repository; no samples, loops,
presets or third-party recordings), then encoded to AAC with macOS
`afconvert`. Night Owl owns them; no licence or credit to anyone else is
required. Regenerating with the script reproduces the same audio.

A story stores only the track's title and artist (the server accepts no
external `music_url`); each viewer plays the copy bundled in its own app.

### More original tracks, and music on posts (build 13, 2026-12-11)

Six more instrumentals were made the same way by the same script
(`python3 scripts/generate_story_music.py city_lights deep_night soft_rain
city_beat sunrise dance_floor`): "Хотын гэрэл", "Гүн шөнө", "Зөөлөн бороо"
(its rain is low-passed noise from the script, not a recording),
"Хотын хэмнэл", "Үүр цайх" and "Бүжгийн талбай", credited as "Night Owl".
The same ten tracks can be added to a photo or words-only post; the post
stores the title and artist, and `posts_music_bundled`
(`202612110003_post_music.sql`) accepts only these titles. Songs by other
artists would need a licence for in-app playback and sharing first.

## Remaining owner verification

Confirm commercial/distribution rights for the owl logo, generated avatar/art assets and any included venue photographs. Keep generation or purchase receipts privately. Existing UGC must be covered by the published terms and report/moderation process; do not use users' private photos in Store screenshots without permission. Final marketing screenshots must come from the actual signed release candidate using approved, non-sensitive demonstration content.
