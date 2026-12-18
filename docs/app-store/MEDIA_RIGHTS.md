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

## App sounds (2026-12-13)

- `assets/sounds/night_owl_chime.wav` (notifications), `night_owl_pop.wav`
  (a chat message while the app is open) and `night_owl_ringback.wav` (what
  the caller hears while the other phone rings): synthesized from scratch,
  no samples, by `scripts/generate_notification_chime.py` and
  `scripts/generate_call_sounds.py`.
- `ios/Runner/night_owl_ring.caf` (the call ringtone, also played by CallKit):
  an original 24-second instrumental generated on 2026-12-13 with ElevenLabs
  Music v2.5 through the owner's Higgsfield account (job
  `9cf67da7-2a8d-4346-98ba-02dcee51d5d1`, 3.49 credits; prompt: an
  instrumental ringtone with a crystal bell hook, soft synth pads and a deep
  bass, 100 bpm, D minor, no vocals), then fitted to a phone by
  `scripts/prepare_ringtone.py`. Two other variants were generated for the
  owner to compare and are not in the app. The owner keeps the Higgsfield
  receipt and should confirm that the plan's terms allow use inside a
  published app before the App Store release.
- `android/app/src/main/res/raw/night_owl_ring.ogg`: the same ringtone for
  Android's in-app ringing screen, converted from the CAF above (IMA4
  decoded with ffmpeg, Ogg Vorbis quality 4). Same source and rights; the
  same confirmation covers a Google Play release.

## Pictures of the Google Play listing (2026-12-18)

- `docs/play-store/listing/*/screenshots`: the app's own screens, drawn by its
  own code (`tools/play_store/make.py`), under a title. The people, places and
  messages in them are invented. Nobody's account, photo or message is shown.
- `docs/play-store/sample-pictures`: the photos inside those screens. `disco`,
  `cocktail`, `mic`, `vinyl`, `stage`, `stage-wide`, `neon` and the avatars cut
  out of them were drawn for this by `tools/play_store/sample_3d.html` and
  `sample_2d.html` (code only, no stock pictures, no generated images).
  `city`, `skyline`, `person-moon` and the view behind `rooftop` are parts of
  the app's own `assets/images/tonight_city.png`, made with the owner's
  Higgsfield account, as is the banner (`feature-graphic.jpg`): the owner's
  confirmation below covers them too.
- The streets of the map are OpenStreetMap's, with the credit visible on the
  picture as in the app.

## Remaining owner verification

Confirm commercial/distribution rights for the owl logo, generated avatar/art assets and any included venue photographs. Keep generation or purchase receipts privately. Existing UGC must be covered by the published terms and report/moderation process; do not use users' private photos in Store screenshots without permission. Final marketing screenshots must come from the actual signed release candidate using approved, non-sensitive demonstration content.
