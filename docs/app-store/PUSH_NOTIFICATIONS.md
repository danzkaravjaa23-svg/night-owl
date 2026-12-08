# Push notifications (APNs) — build 7, follow-up 2026-12-08

Night Owl sends an iOS push for every new direct message and activity
notification (comment, like, follow, …) even when the app is closed. While the
app is open, no banner is shown; the in-app chime and live lists cover it
(the self-test notification is the one exception: it always shows).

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

Added by `202612080001_push_delivery_log_and_self_test.sql` (2026-12-08):

- **Delivery log.** `push_sent_at` on a message or notification means the row
  was *claimed* (decided once), not that anything was delivered. Evidence of
  delivery is in `admin_private.push_log`: one row per device attempt with
  Apple's HTTP status and reason and the last 6 characters of the device
  token, or one row with status 0 and our own reason when a claimed row was
  skipped (`no_device`, `rate_limited`, `blocked`, `banned`) or nothing reached
  Apple (`network`, `timeout`, `key`). No message text, no full token. Rows
  are deleted after 30 days. The function also prints one JSON line per call
  (Edge Function logs) and still answers a constant `202 {}`.
- **One retry.** A device is tried a second time after 0.5 s when the request
  threw, or Apple answered 5xx, 429 or 403 `ExpiredProviderToken` (the provider
  token is signed again first). Permanent answers are never retried. One Apple
  attempt is capped at 4 s and the trigger waits 15 s for the function.
- **Self-test.** `request_push_test()` (signed-in user) sends one fixed-text
  push to the caller's own devices, at most 3 per 10 minutes;
  `push_test_result(id)` returns Apple's answer for it. Build 8 offers this as
  Settings → "Туршилтын мэдэгдэл илгээх".
- **Permission state.** Build 8 reports the notification permission and the
  app build number per account (`report_push_state`, table
  `public.push_device_state`, no device identifier), so an account without a
  device can be told apart: never asked, refused, switched off, or on an older
  build (no row at all).
- **Hourly limit.** Only pushed messages the recipient has not read count
  toward `max_per_sender_hour`, so an open conversation never reaches it.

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

## Verified delivery (2026-12-08)

- `202612080001_push_delivery_log_and_self_test.sql` applied on staging and
  `push-dispatch` redeployed from `build/push-dispatch/index.ts` (SHA-256
  prefix `96f58f73b53430d9`, JWT verification still off).
- A self-test row for the owner account was claimed 2 s after insert and
  Apple answered **200 for both registered devices** (production, token tails
  `738261` and `a85297`, one attempt each). The APNs key, team, topic and
  token environment are therefore correct end to end. A second self-test at
  13:37 UTC (app fully closed, phone locked) was confirmed by the owner as a
  banner on the lock screen.
- Still open: only that one account has devices; other testers need build 7
  or later and to allow notifications. A direct-message push between two real
  accounts has not been observed yet.

## Verify and troubleshoot (staging SQL Editor, read-only)

```sql
-- Who can receive a push, and what did each account last report?
select p.username, count(t.token) as devices, s.permission, s.app_build, s.updated_at
  from public.profiles p
  left join public.push_tokens t on t.user_id = p.id
  left join public.push_device_state s on s.user_id = p.id and s.platform = 'ios'
 group by p.id, p.username, s.permission, s.app_build, s.updated_at
 order by devices desc;

-- What happened to the last pushes?
select created_at, kind, status, reason, attempts, environment, token_tail
  from admin_private.push_log order by id desc limit 30;

-- Claimed rows with no log row at all: the function failed after the claim.
select 'message' as kind, m.id, m.push_sent_at from public.messages m
 where m.push_sent_at > now() - interval '1 day'
   and not exists (select 1 from admin_private.push_log l where l.kind = 'message' and l.row_id = m.id)
union all
select 'notification', n.id, n.push_sent_at from public.notifications n
 where n.push_sent_at > now() - interval '1 day'
   and not exists (select 1 from admin_private.push_log l where l.kind = 'notification' and l.row_id = n.id);

-- Did the trigger reach the function? (pg_net keeps answers only a few hours.)
select id, status_code, timed_out, error_msg, created from net._http_response order by created desc limit 20;
```

Send yourself a test without the app (replace the username):

```sql
insert into public.push_tests(user_id) select id from public.profiles where username = 'USERNAME';
-- a few seconds later:
select created_at, status, reason, attempts, token_tail from admin_private.push_log
 where kind = 'test' order by id desc limit 5;
```

| Log row | Meaning | What to do |
| --- | --- | --- |
| 200 | Apple accepted the push for that device. | If no banner appears: the app was open (by design), Focus or notification settings on the phone, or the phone is offline (Apple keeps it for 24 h). |
| 0 `no_device` | The recipient has no registered device. | They must be on build 7 or later and allow notifications (Settings → "Push мэдэгдэл"). |
| 0 `rate_limited` | More than `max_per_sender_hour` unread pushes from that sender in an hour. | Normal for a flood; raise the limit in `push_config` only if real chats hit it. |
| 0 `blocked` / `banned` | The pair is blocked, or one side is banned. | Nothing. |
| 0 `key` | `APNS_PRIVATE_KEY` cannot be parsed or used. | Paste the `.p8` again (whole file, including the BEGIN and END lines). |
| 0 `timeout` / `network` | Apple was not reached within 4 s, twice. | Usually transient; check again later. |
| 403 `InvalidProviderToken` | The pasted `.p8` is not the key named by `APNS_KEY_ID`, or `APNS_TEAM_ID` is wrong. | First check that the `.p8` pasted is the one for `APNS_KEY_ID`. |
| 403 `ExpiredProviderToken` | Provider token too old; retried once with a new one. | Nothing unless it repeats. |
| 400 `BadTopic` / `TopicDisallowed` / `MissingTopic` | `APNS_TOPIC` is not the bundle id, or the key lacks APNs for it. | Fix `APNS_TOPIC`; check the key's services. |
| 400 `BadDeviceToken` / `DeviceTokenNotForTopic`, 410 `Unregistered` | The token is for the other APNs environment, another app, or the app was removed. | The function deletes the token; the app registers again on its next launch. |
| 429 `TooManyProviderTokenUpdates` | Provider token signed too often. | Tell the engineer; needs a shared token cache. |
| 429 `TooManyRequests` | Too many pushes to one device. | Nothing. |

No log row and no claim (`push_sent_at` empty) for a fresh row means the
trigger never reached the function: check `push_config.enabled`,
`dispatch_url` and `net._http_response`.

## Turn off / roll back

- Stop all pushes immediately: `update admin_private.push_config set enabled = false;`
- Remove completely: drop the two triggers (`push_dispatch_message`,
  `push_dispatch_notification`); the tables and columns are inert without them.

## Tests

- `deno test -A tools/deployment/tests/push_notifications_fixture.test.ts` — SQL on PGlite (Postgres 16), both migrations applied.
- `deno test -A tools/deployment/tests/push_delivery_log_fixture.test.ts` — delivery log, self-test, permission state, hourly limit, message-request order.
- `deno test -A supabase/functions/push-dispatch/tests/dispatch_test.ts` — APNs signing, payload, retry, result recording, token cleanup.
- `flutter test test/push_notifications_test.dart test/nav_unread_badge_test.dart`.
