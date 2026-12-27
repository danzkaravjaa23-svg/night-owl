#!/bin/bash
# Build, sign and verify one TestFlight candidate (staging backend, external
# distribution). This is the recipe used for builds 4-7, kept in the repo
# because the scratch copy kept getting lost. It uploads nothing: the owner
# uploads the verified IPA with scripts/app_store_connect_upload.py.
#
# Usage: tools/deployment/build_ios_candidate.sh <build-number>
# Optional environment:
#   NIGHTOWL_PROFILE_UUID  installed App Store profile (default: the push-enabled one)
#   NIGHTOWL_BACKEND_DEFINES  public backend config already validated for staging
#
# Needs a clean tree for everything that ends up in the binary. Writes only
# under build/ios-signing/ (git-ignored) and /private/tmp.
set -euo pipefail
umask 077
BN="${1:-}"
case "$BN" in ''|*[!0-9]*) echo "usage: $0 <build-number>"; exit 2 ;; esac
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
cd "$(dirname "$0")/../.."
CONFIG="${NIGHTOWL_BACKEND_DEFINES:-build/ios-signing/d56e6efcf10dd98d567a388e05aa4c52a3393a65-1.0.0-3-staging-external/backend-defines.json}"
PROFILE="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/${NIGHTOWL_PROFILE_UUID:-82b02ee5-2848-4e2e-8395-845df4873051}.mobileprovision"
test -f "$CONFIG" || { echo "MISSING backend defines: $CONFIG"; exit 2; }
test -f "$PROFILE" || { echo "MISSING provisioning profile"; exit 2; }
DD=$(mktemp -d /private/tmp/nightowl-ios-derived-data.XXXXXX)
echo "STEP preflight"; python3 tools/deployment/ios_preflight.py
test -z "$(git status --porcelain --untracked-files=normal -- ios lib assets web pubspec.yaml pubspec.lock tools/deployment/ios_preflight.py tools/deployment/ios_signing.py tools/deployment/build_admin_clients.py)" || { echo "DIRTY TREE"; exit 3; }
COMMIT=$(git rev-parse HEAD)
BUNDLE="$(pwd)/build/ios-signing/${COMMIT}-1.0.0-${BN}-staging-external"
test ! -e "$BUNDLE" || { echo "BUNDLE EXISTS: $BUNDLE"; exit 3; }
META=$(mktemp -d /private/tmp/nightowl-signing-metadata.XXXXXX); trap 'rm -rf "$META"' EXIT
security cms -D -i "$PROFILE" > "$META/profile.plist"
security find-identity -v -p codesigning > "$META/identities.txt"
echo "STEP prepare"; python3 tools/deployment/ios_signing.py prepare --config "$CONFIG" --environment staging --profile-plist "$META/profile.plist" --identities "$META/identities.txt" --source-commit "$COMMIT" --build-number "$BN" --output "$BUNDLE"
PUUID=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["profile_uuid"])' "$BUNDLE/input-receipt.json")
ISHA=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["signing_identity_sha1"])' "$BUNDLE/input-receipt.json")
echo "STEP pub-get"; flutter pub get --enforce-lockfile > "$BUNDLE/pub-get.log" 2>&1 || flutter pub get --offline --enforce-lockfile > "$BUNDLE/pub-get.log" 2>&1
echo "STEP flutter-config"; flutter build ios --config-only --release --no-codesign --no-pub --build-name=1.0.0 --build-number="$BN" --dart-define=DEVICE_PREVIEW=false --dart-define-from-file="$BUNDLE/backend-defines.json" > "$BUNDLE/flutter-config.log" 2>&1
echo "STEP archive (several minutes)"; xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -jobs 1 -configuration Release -destination 'generic/platform=iOS' -archivePath "$BUNDLE/Runner.xcarchive" -derivedDataPath "$DD" DEVELOPMENT_TEAM=DAVM2JZ4NN CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$ISHA" NIGHTOWL_APP_PROFILE_UUID="$PUUID" archive > "$BUNDLE/archive.log" 2>&1 || { echo "ARCHIVE FAILED"; tail -30 "$BUNDLE/archive.log"; exit 4; }
echo "STEP export"; xcodebuild -exportArchive -archivePath "$BUNDLE/Runner.xcarchive" -exportOptionsPlist "$BUNDLE/ExportOptions.plist" -exportPath "$BUNDLE/export" > "$BUNDLE/export.log" 2>&1 || { echo "EXPORT FAILED"; tail -30 "$BUNDLE/export.log"; exit 5; }
IPA=$(ls "$BUNDLE"/export/*.ipa)
echo "STEP verify"; X=$(mktemp -d /private/tmp/nightowl-ipa-verify.XXXXXX)
unzip -tq "$IPA" >/dev/null && ditto -x -k "$IPA" "$X"
APP="$X/Payload/Runner.app"
python3 tools/deployment/ios_signing.py verify --app "$APP" --prepared "$BUNDLE" --generated-config ios/Flutter/Generated.xcconfig --receipt "$BUNDLE/artifact-receipt.json"
codesign -d --extract-certificates="$X/cert" "$APP" 2>/dev/null; CSHA=$(shasum -a 1 "$X/cert0" | cut -d' ' -f1 | tr a-f A-F); [ "$CSHA" = "$ISHA" ] && echo "cert0 matches identity"
[ "$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Info.plist")" = "$BN" ] || { echo "WRONG build number in Info.plist"; exit 6; }
echo "CFBundleVersion $BN"
ASSETS="$APP/Frameworks/App.framework/flutter_assets/assets"
test -f "$ASSETS/sounds/night_owl_chime.wav" || { echo "MISSING chime"; exit 6; }
echo "chime asset bundled"
for s in night_owl_pop.wav night_owl_ringback.wav; do test -f "$ASSETS/sounds/$s" || { echo "MISSING sound $s"; exit 6; }; done
test -f "$APP/night_owl_ring.caf" || { echo "MISSING ringtone"; exit 6; }
echo "call sounds and ringtone bundled"
for m in night_street neon_line moonlight disco_owl; do test -f "$ASSETS/music/$m.m4a" || { echo "MISSING music $m"; exit 6; }; done
echo "story music bundled"
ENTITLEMENTS=$(codesign -d --entitlements :- "$APP" 2>/dev/null || true)
case "$ENTITLEMENTS" in
  *"<key>aps-environment</key><string>production</string>"*) echo "aps-environment production" ;;
  *) echo "MISSING aps-environment=production"; exit 6 ;;
esac
rm -rf "$X" "$DD"
echo "IPA $(basename "$IPA") $(stat -f%z "$IPA") bytes sha256=$(shasum -a 256 "$IPA" | cut -d' ' -f1)"
echo "BUNDLE $BUNDLE"
echo "BUILD $BN DONE"
