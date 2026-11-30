# Push notifications (APNs) — build 7

Night Owl sends an iOS push for every new direct message and activity
notification (comment, like, follow, …) even when the app is closed. While the
app is open, no banner is shown; the in-app chime and live lists cover it.

## How it works

1. `public.messages` / `public.notifications` AFTER INSERT triggers call
   `public.push_dispatch_enqueue()`, which posts `{kind, id}` through `pg_net`
   to the `push-dispatch` Edge Function — only when
   `admin_private.push_config.enabled` is true.
2. The function calls the service-role-only `public.push_claim(kind, id)`.
   It claims the row once (`push_sent_at`), skips rows older than 15 minutes,
   applies a per-sender hourly limit (30), skips blocked or banned pairs, hides
   message-request text ("Танд мессежийн хүсэлт илгээлээ"), and returns the
   recipient's device tokens, alert text and the screen to open.
3. The function signs an APNs provider token (ES256, reused for 50 minutes)
   and sends one alert per device with the `night_owl_chime.wav` sound. Tokens
   Apple reports as gone (410 / BadDeviceToken) are removed.
4. The app (`PushNotificationsListener`) asks once for permission after a
   short explanation, registers the device token for the signed-in account
   (`register_push_token`), unregisters it on log-out or when Settings →
   "Push мэдэгдэл" is turned off, and opens the tapped route
   (`/dm/<id>`, `/post/<id>`, `/creator/<id>`, `/notifications` only).

`push-dispatch` runs with gateway JWT verification off (`supabase/config.toml`)
because the database trigger has no user session. It accepts only `{kind, id}`;
everything else is decided inside `push_claim`, so a forged call cannot send a
second or different push.

## Go-live order (staging only; production is untouched)

1. **Apple Developer (owner)**
   - Identifiers → `com.nightowl.ub.nightOwlUb` → enable **Push Notifications** → Save.
   - Keys → **+** → name "Night Owl Push", tick **Apple Push Notifications service (APNs)**,
     environment *Sandbox & Production* → Register → **Download** the `.p8` once
     into `~/Night Owl Apple Access 2026-11-04/` and note the 10-character Key ID.
   - Profiles → the App Store profile for Night Owl turns *Invalid* after the
     capability change → Edit → Save → Download → double-click to install.
2. **Supabase staging** (`sreojqqqhdzkfsrbvlpl`)
   - SQL Editor: run `supabase/migrations/202612010001_push_notifications.sql`.
   - Edge Functions → new function `push-dispatch`, paste
     `build/push-dispatch/index.ts` (from `python3 tools/deployment/bundle_push_dispatch.py`),
     turn **Enforce JWT verification off** for this function only.
   - Edge Function secrets: `APNS_TEAM_ID=DAVM2JZ4NN`, `APNS_KEY_ID=<key id>`,
     `APNS_TOPIC=com.nightowl.ub.nightOwlUb`, `APNS_PRIVATE_KEY=<contents of the .p8>`
     (the owner pastes the key; it is never printed or committed).
   - SQL: `update admin_private.push_config set enabled = true,
     dispatch_url = 'https://sreojqqqhdzkfsrbvlpl.supabase.co/functions/v1/push-dispatch';`
3. **Build 7** with the regenerated profile; `ios_signing.py` now requires
   `aps-environment = production`. Owner uploads, answers export compliance;
   then add to Night Owl Internal and Early Access.

## Staging status (2026-11-30)

- Apple: Push Notifications enabled on `com.nightowl.ub.nightOwlUb`; App Store
  profile regenerated with `aps-environment=production`
  (UUID `82b02ee5-2848-4e2e-8395-845df4873051`, installed for Xcode).
- APNs key: the first key "Night Owl Push" (`U27953VY66`) was never saved to
  disk; it was never used and was revoked on 2026-11-30. The live key is
  "Night Owl Push 2" (Key ID `SKP9KSFUC8`, Sandbox & Production, team scoped);
  `APNS_KEY_ID` on staging was replaced with it on 2026-11-30 (digest checked).
- Supabase staging: migration applied (SQL Editor; Supabase additionally
  enabled RLS on `admin_private.push_config`, now part of the migration);
  verified functions, triggers, grants and `push_config.enabled = false`.
  `push-dispatch` deployed from `build/push-dispatch/index.ts`
  (SHA-256 prefix `e785bfcd609d871e`) with JWT verification off.
  Secrets set: `APNS_TEAM_ID`, `APNS_KEY_ID`, `APNS_TOPIC`, `APNS_PRIVATE_KEY`
  (pasted by the owner 2026-11-30; the `.p8` lives only in the private
  Apple Access folder, mode 600).
- Dispatch enabled 2026-11-30: `push_config.enabled = true`, `dispatch_url`
  set to the staging `push-dispatch` URL (30 per sender per hour, 15-minute
  freshness). At that moment 0 devices had registered a token.

## Turn off / roll back

- Stop all pushes immediately: `update admin_private.push_config set enabled = false;`
- Remove completely: drop the two triggers (`push_dispatch_message`,
  `push_dispatch_notification`); the tables and columns are inert without them.

## Tests

- `deno test -A tools/deployment/tests/push_notifications_fixture.test.ts` — SQL on PGlite (Postgres 16).
- `deno test -A supabase/functions/push-dispatch/tests/dispatch_test.ts` — APNs signing, payload, token cleanup.
- `flutter test test/push_notifications_test.dart test/nav_unread_badge_test.dart`.
