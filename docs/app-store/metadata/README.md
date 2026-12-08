# App Store metadata drafts

Prepared 2026-11-03; setup updated 2026-11-04. Name, subtitle, promotional text, description and keywords have been saved as draft metadata for App Store Connect app `6830714135`, version `1.0.0`. They are not published and do not establish that the iOS app is ready to submit. `review_notes.txt` remains a local gated draft. Complete the current submission gates before adding a build for review. This README is not store copy.

`en-US` is the created record's primary listing locale and Apple accepted the name `Night Owl UB`. The app's main interface is Mongolian; the English description states this explicitly. Review the final wording before submission. No English app localization, physical-device test, or signed build is implied by these files.

## Fields and limits

The values below exclude each file's final newline. All fields are UTF-8 plain text; no HTML or Markdown is needed in the copied fields. The short fields are ASCII, so character and UTF-8 byte counts match.

| File in `en-US/` | Draft length | Apple limit |
|---|---:|---|
| `name.txt` | 12 | 30 characters |
| `subtitle.txt` | 27 | 30 characters |
| `promotional_text.txt` | 151 | 170 characters |
| `keywords.txt` | 88 | 100 UTF-8 bytes |
| `description.txt` | 1755 | 4000 characters |
| `review_notes.txt` | 3971 | 4000 UTF-8 bytes |

Keywords are separated by commas without spaces, contain no duplicate terms or app-name words, and each term has more than two characters. `UB` is intentionally omitted from keywords.

Limits were checked against Apple's [App information](https://developer.apple.com/help/app-store-connect/reference/app-information/app-information) and [Platform version information](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information) on 2026-11-03. Name and subtitle allow 30 characters; promotional text allows 170, description 4,000, keywords 100 UTF-8 bytes and review notes 4,000 UTF-8 bytes. Recheck the actual fields before copying. A first version has no What's New field, so no update-history text is supplied.

## Before using these drafts

The description reflects current source capabilities: optional canonical venue tags, today's active stories in Ulaanbaatar time, a rolling 168-hour post-activity window, 3D map emotions, profiles, follows, messaging, reports, blocks and appearance choices. It does not claim live crowd measurements, guaranteed opening status, universally verified businesses, calls, streaming, delivered push notifications or native validation. The app remains free, and payments are deferred.

`review_notes.txt` starts with an explicit draft/rollout gate and describes the publish-immediately model prepared on 2026-11-07 (`supabase/migrations/202611070001_ugc_publish_immediately.sql`, applied to staging on 2026-11-07, not yet in production): a server text-filter hold, holds for media swaps and edits of rejected content, reporter-only hiding of reported posts/Reels, stories, comments, notes, reviews and collections, a hold after 3 established reporters (5 for a profile), and pre-moderated venues and events. It also covers canonical Reel retry, selected-message reports and durable deletion recovery. The response wording ("aims to act on reports within 24 hours") needs owner confirmation. Remove the draft-only status paragraph only after final hosted/device acceptance; revalidate the resulting field before submission. Its last paragraph now says that the app asks for notification permission and that push is optional and currently enabled on the beta backend only (2026-12-08); re-check that sentence when push is enabled on production. It assumes a valid review account will be entered separately in App Store Connect's private Sign-in Information fields. No account, password or review contact is included here. Create and verify suitable review access and the walkthrough on the actual submission build before using the notes; keep credentials out of Git and chat. The [review test plan](../REVIEW_TEST_PLAN.md) and current submission report describe remaining verification.

Confirm the privacy/support URLs, moderation and account-deletion operation, privacy answers, age-rating questionnaire, Apple sign-in, signing and native-device checks in the [submission pack](../../APP_STORE_SUBMISSION.md) and [release readiness report](../../RELEASE_READINESS.md). The app's 18+ community acknowledgment does not set the App Store age rating. Screenshots must come from the final eligible native build; browser/widget captures are development evidence only. The App ID and Store record now exist; see [setup evidence](../evidence/apple-store-setup.json). No signed upload, review submission or publication has been performed. App Privacy declarations, content rights and age ratings are not finalized by saving listing text.

## TestFlight beta texts

`testflight/en-US/` holds the beta description, What to Test and TestFlight reviewer notes. They describe the publish-immediately model, which is **live on staging since 2026-11-07 05:52Z**; the three TestFlight texts were saved to App Store Connect on 2026-11-07 (the reviewer notes without any draft lines). Enter any of them in App Store Connect only after `202611070001` is applied to staging and its postflights pass there, the owner confirms the moderation response wording, and the sign-in/provider and sign-up sentences are re-checked against staging `/auth/v1/settings`. `review-notes-draft.txt` starts with a LOCAL DRAFT line and ends with a "Readiness gaps" paragraph; neither is pasted. Without those two parts the notes are about 3,000 UTF-8 bytes; What to Test is about 2,040 characters and the beta description 1,181 characters.

**2026-12-08:** `testflight/en-US/beta-description.txt` was edited and is **not yet saved** in App Store Connect: the sentence about the older "sent for review" message was removed (fixed since build 4), push is no longer listed as missing, and one sentence for build 7 or later explains how to turn notifications on. Until the owner pastes it into TestFlight > Test Information, the saved beta description is the 2026-11-07 text. `testflight/mn/` holds the Mongolian tester invitation (`tester-invite.txt`, link placeholder only) and a follow-up message about notifications for existing testers (`tester-followup-push.txt`); the owner sends these to testers, they are not App Store Connect fields. Text pasted into App Store Connect must use plain characters (no check marks, arrows or bullet symbols; App Store Connect answered HTTP 409 to them on build 6).
