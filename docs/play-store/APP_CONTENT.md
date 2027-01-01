# Google Play: the answers and what they rest on

Prepared on 2026-12-18. The owner fills the forms in; the steps in Mongolian are in [OWNER_STEPS.md](OWNER_STEPS.md). Nothing here has been entered in the Play Console yet. When the app changes, this file changes with it: the answers are declarations by the owner, and Google compares them with the app.

Package `com.nightowl.ub.night_owl_ub` (permanent after the first upload). Category **Social**. Free. Contact e-mail `osokhe@gmail.com`, website `https://nightowl-ub.netlify.app`. Default language `mn-MN`, second language `en-US`. Texts and pictures are in [listing](listing); `python tools/play_store/make.py` makes the pictures again.

## App content

| Form | Answer | Rests on |
|---|---|---|
| Privacy policy | `https://nightowl-ub.netlify.app/privacy.html` | `web/privacy.html`, Mongolian and English |
| Ads | No ads | no advertising code; the build check refuses `AD_ID` |
| Advertising ID | Not used | same |
| App access | Restricted: the sign-in of the review account | the account made for Apple's review is on the same (staging) server; only the owner types its address and password into the form |
| Target audience | 18 and over, nothing younger | setup cannot be finished without confirming 18+; `web/terms.html` |
| News, government, financial features, health | None | - |
| Data safety | [data_safety.csv](data_safety.csv) | the table below |
| Child safety standards | see below | `web/child-safety.html` |
| Location permission (form from December 2026, required from 2027-01-27) | Precise location, only while the app is open, when the person taps it | see below |
| Photo and video permissions | Not asked for | posts, stories and chats use the phone's own photo picker; the build check refuses `READ_MEDIA_*` |
| Foreground service permissions | Microphone, for the voice and video calls between people inside the app. Needs a link to a short video of a call that goes on with the screen off | `CallService.kt` (`FOREGROUND_SERVICE_MICROPHONE`) runs only while a call is on and stops when it ends; without it Android silences the microphone when the screen turns off or another app is opened |

Text for **App access** (with the address and password in their own fields):

> The app is in Mongolian. Choose "Имэйлээр нэвтрэх" (sign in with email) and use this account. On the first sign-in, tap through three introduction pages ("EN" at the top switches to English), confirm a username, tick the 18+ and community rules box and save. The map and the places can also be seen without an account. Account deletion: Профайл > Тохиргоо > Бүртгэл устгах.

## Content rating

The questionnaire is only visible in the Play Console. Category: social or communication. Facts for its questions:

- People write to each other, send pictures, videos, files and voice messages, call each other and broadcast live. What they publish is visible at once.
- It is moderated: a list of prohibited words, links and phone numbers are held back; an automatic check sorts for the moderators and can hide the gravest things until a person decides (once it is switched on); reporting in the app for posts, stories, comments, reviews, profiles, messages, events, places and lives; content that several people report is hidden until a moderator decides; blocking and muting.
- A person can show others a place: by choosing it for a post or story, checking in, or sending their own position in a chat. Never by itself.
- The app's own content has no violence, no sex, no bad language, no gambling and no drugs. The list of places contains bars, pubs and clubs. No alcohol is sold or ordered.
- No purchases, no prizes with a money value ("Өд" are points without a price that cannot be sent to anyone).
- No open web browser; links open outside the app.

## Child safety standards

- Link: `https://nightowl-ub.netlify.app/child-safety.html` (must be published before this form is sent; it names the app, forbids child sexual abuse and exploitation, says how to report and what happens then).
- In-app reporting: yes, on every kind of content, on profiles and messages, and inside a live.
- Contact: the owner, `osokhe@gmail.com`.
- The declarations about removing confirmed abuse material, reporting it to the authorities and following the law are the owner's own promise. Read the page before ticking them.

## Location

`ACCESS_FINE_LOCATION` is asked for when somebody taps "my location" on the map, looks for places nearby, adds a place to a story or sends a place in a chat. Reason why approximate is not enough: places are matched within about 150 metres and the person sends their own spot to a friend; approximate location is off by kilometres. There is no background location (the service that geolocator brings is removed in the manifest).

## Data safety

Collected, encrypted on the way, nothing shared or sold. Supabase and LiveKit process it for the app, which the form does not count as sharing, and neither does it count what people send to each other themselves.

Two things of build 42 do not change the answers, but they belong to the same reasoning (both are off until the owner puts in their keys):

- **OpenAI and Telegram** (`supabase/functions/moderator`): new posts, stories and comments of open accounts, and whatever is reported, are scored by OpenAI, and what looks wrong is told to the moderators' closed Telegram group. They work for the app, and the person agrees to it beside the rules box in the setup (`CommunityRules.autoCheck`).
- **GIPHY** (`gif_search.dart`): the phone itself sends the words of a GIF search, and with them its IP address, to GIPHY. The person starts that search in a field that says "GIPHY-ээс хайх", with "Powered by GIPHY" under it. The form does not count what somebody sends off themselves and expects to. Nothing else of the chat goes there.

| Data | Why | Required |
|---|---|---|
| Name | profile | optional |
| E-mail address | sign-in, account letters | required |
| User IDs | account ID and username | required |
| Phone number | the number of a place, when its owner fills it in (`venue_edit_screen.dart`) | optional |
| Other info | the confirmation of being 18+ and of the rules | required |
| Approximate location | the IP address in the servers' logs | required |
| Precise location | a place sent in a chat | optional |
| Other in-app messages | chats, comments in lives | optional |
| Photos, videos | posts, stories, chats, profile pictures | optional |
| Voice or sound recordings | voice messages | optional |
| Contacts | who follows whom and who called whom; the phone's address book is never read: a friend to invite is chosen in the phone's own list, and that one number stays on the phone | optional |
| Diagnostics | requests and errors in the servers' logs; no crash reporting | required |
| Files and docs | files sent in a chat | optional |
| App interactions | views, likes, saved places; usage statistics only for people who switch them on | required |
| In-app search history | searches pass through the servers' logs | required |
| Other user-generated content | bio, posts, comments, reviews, notes, polls | optional |
| Other actions | check-ins, event answers, reports, points | optional |

"Required" is what nobody can avoid by using the app; Google asks for it as soon as it holds for anybody.

**Device or other IDs** is not ticked: the Android app has no push notifications yet. When they come, add `DEVICE_ID` in `tools/deployment/play_data_safety.py`, and change the privacy policy and the release notes.

Account creation: e-mail with password, and Google or Apple. Deletion: in the app and, without it, by `https://nightowl-ub.netlify.app/delete-account.html`.

## Before anybody outside the test can install it

1. The pages `child-safety.html`, `delete-account.html`, `privacy.html`, `terms.html` and `support.html` of this branch are public. The app shows the same files itself (`PolicyScreen`): publish a changed text together with a build.
2. The function `delete-account` with the fix of 2026-12-18 is on the server the build uses; without it an account that sent a picture or voice message in a chat cannot be deleted.
3. The SHA-1 of the key that Google signs with (Play Console > App integrity) is added in Google Cloud beside the present one. Until then "sign in with Google" opens the browser instead of the list of accounts.
4. The public release needs the production server brought up to date and account deletion switched on there.
