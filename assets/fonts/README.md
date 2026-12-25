# Bundled app fonts

All but the last four of these unmodified TTFs are the exact files described by the resolved
`google_fonts` **6.3.3** package (the pubspec constraint is `^6.2.1`). They were
downloaded from Google's `fonts.gstatic.com` CDN and checked against the
package's expected SHA-256 and byte length. `manifest.json` records each
immutable source URL, checksum, length, weight, and license provenance.

The app's own font is Montserrat. The owner chose it on 2026-12-16 from six
samples, in place of Montserrat (chosen a day earlier in place of Inter), after a
tester asked for a nicer font. Every weight has all the Mongolian letters,
Ө and Ү included; the offline test checks each one.

Montserrat Regular has thin strokes (71 units of 1000; Onest had 85), which
made small text faint on a phone. Plain text therefore uses Medium (96) through
`AppTextStyles.reading`; do not ask for `FontWeight.w400` in app text.

Only variants requested by the current code are included:

| Family | Normal weights | Used by |
| --- | --- | --- |
| Montserrat | 400, 500, 600, 700, 800 | App theme, text tokens, wordmark (pubspec family) |
| JetBrains Mono | 400 | Monospaced text tokens; story text option 3 (it replaced Bebas Neue, which has no Cyrillic) |
| Manrope | 800 | Story text option 0 |
| Playfair Display | 700 | Story text option 1 |
| Pacifico | 400 | Story text option 2 |
| Lobster | 400 | Story text option 4 (pubspec family) |
| Caveat, Comfortaa, Oswald | one variable file each | Story text options 5, 6, 7 (pubspec families; the weight is set with `fontVariations`) |

Lobster, Caveat, Comfortaa and Oswald were added on 2026-12-26, with the owner's
word, from the fonts' own repository (`github.com/google/fonts`, the commit in
`manifest.json`).

Montserrat is also declared as a pubspec font family (`flutter > fonts` in
`pubspec.yaml`, one file per weight: 400, 500, 600, 700, 800). The engine
registers it at launch. `ThemeData(fontFamily: 'Montserrat')` and `AppTextStyles`
(`AppTextStyles.fontFamily`) use that family, so every weight renders from its
own file instead of an emboldened Regular. App code does not call
`google_fonts` outside `lib/core/theme/` and the story editor
(`test/design_token_ratchet_test.dart` enforces this). The package now serves
only JetBrains Mono (`AppTextStyles.mono`/`monoSm`) and the four story font
options, all from these bundled files.

The story selector changes family, not weight. `google_fonts` finds these
filenames through Flutter's asset manifest before consulting device storage or
the network. `AppFonts.configure()` disables
runtime font downloads and registers the five OFL licenses with Flutter's
`LicenseRegistry`. Font assets total **1,047,628 bytes**; licenses total
**22,024 bytes**. No dynamic download or font transformation is part of a build.

All five families use SIL Open Font License 1.1. The accompanying original
copyright notices and full licenses are included as `<Family>-OFL.txt`, copied
from the official `google/fonts` repository at the commit in `manifest.json`.
Fonts were not renamed internally, subsetted, or otherwise modified.

When adding a family/weight or updating `google_fonts`, use the new resolved
package's `GoogleFontsFile` descriptor, keep the loader's filename suffix
(for example, `Montserrat-SemiBold.ttf`), verify its SHA-256 and byte length, and
update the manifest, license registration, and offline test. A new Montserrat
weight also goes into the pubspec `Montserrat` family with its `weight:`. Do not
silently enable runtime downloads to cover a missing asset.

Verification: `flutter test --no-pub test/bundled_fonts_test.dart`. The test
clears the package's memory cache, forbids disk-cache fallback and HTTP, then
loads the current app styles and all story font variants from the real asset
manifest. It also verifies every packaged font and license checksum, checks
that `pubspec.yaml` and the built `FontManifest.json` declare the five Montserrat
files as one family with their weights, and checks that each Montserrat weight
renders its own file (no synthetic bold). `test/flutter_test_config.dart`
registers the Montserrat family from `FontManifest.json` before every test, so
widget tests and visual captures measure real Montserrat metrics.

On a Windows checkout with `core.autocrlf=true`, Git writes the license `.txt`
files with CRLF line endings, so the license checksum check fails locally. The
committed files use LF and match the pinned bytes.
