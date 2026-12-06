#!/usr/bin/env bash
# release-appstore.sh — archive the iPhone app (with its keyboard) for the App
# Store, and optionally export or upload it.
#
#   ./scripts/release-appstore.sh archive   # Release archive only, signed with the development
#                                           # profiles the dev builds already made.
#   ./scripts/release-appstore.sh export    # + an App Store .ipa in build/appstore/export
#   ./scripts/release-appstore.sh upload    # + upload to App Store Connect (TestFlight)
#
# `export` and `upload` sign with the Apple Distribution certificate and let
# Xcode create or refresh the App Store provisioning profiles, so both contact
# Apple. `upload` also needs an App Store Connect API key (Users and Access >
# Integrations > Team Keys, role App Manager or Admin):
#
#   ASC_KEY_ID=XXXXXXXXXX ASC_ISSUER_ID=xxxxxxxx-xxxx-... ./scripts/release-appstore.sh upload
#
# The key file is read from ~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8.
#
# The version shown in the store is MARKETING_VERSION in project.yml. The build
# number is main's commit count, so every upload from a newer main is accepted
# (App Store Connect refuses a build number it has seen for that version).
# Uploads run from main only: a feature branch's count can be higher than
# main's later count, and then main's next upload would be refused.
set -euo pipefail
cd "$(dirname "$0")/.."

TEAM_ID="22CTWHGWQQ"
OUT="build/appstore"
ARCHIVE="$OUT/SimplePolish.xcarchive"
EXPORT_DIR="$OUT/export"

fail() { printf "\033[1;31m✗ %s\033[0m\n" "$1" >&2; exit 1; }
step() { printf "\n\033[1m→ %s\033[0m\n" "$1"; }

MODE="${1:-}"
[[ "$MODE" =~ ^(archive|export|upload)$ ]] || fail "Usage: ./scripts/release-appstore.sh archive|export|upload"

if [[ "$MODE" == upload ]]; then
  [[ -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" ]] || fail "upload needs ASC_KEY_ID and ASC_ISSUER_ID"
  KEY_PATH="$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8"
  [[ -f "$KEY_PATH" ]] || fail "No API key at $KEY_PATH"
  # What gets uploaded must be a commit anyone can find again.
  [[ -z "$(git status --porcelain)" ]] || fail "Commit or discard local changes before uploading"
  [[ "$(git rev-parse --abbrev-ref HEAD)" == main ]] || fail "Upload from main, so build numbers only go up"
fi

BUILD_NUMBER="$(git rev-list --count HEAD)"
MARKETING_VERSION="$(awk -F'"' '/MARKETING_VERSION:/ { print $2; exit }' project.yml)"
[[ -n "$MARKETING_VERSION" ]] || fail "Couldn't read MARKETING_VERSION from project.yml"

step "Archiving SimplePolish $MARKETING_VERSION ($BUILD_NUMBER)"
xcodegen generate
rm -rf "$ARCHIVE" "$EXPORT_DIR"
mkdir -p "$OUT"
xcodebuild archive \
  -project SimplePolish.xcodeproj \
  -scheme SimplePolish \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER"

step "Checking the archive"
APP="$ARCHIVE/Products/Applications/SimplePolish.app"
KEYBOARD="$APP/PlugIns/SimplePolishKeyboard.appex"
[[ -d "$KEYBOARD" ]] || fail "The keyboard extension isn't in the app"
for bundle in "$APP" "$KEYBOARD"; do
  version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$bundle/Info.plist")"
  [[ "$version" == "$BUILD_NUMBER" ]] || fail "$(basename "$bundle") has build $version, expected $BUILD_NUMBER"
  [[ -f "$bundle/PrivacyInfo.xcprivacy" ]] || fail "$(basename "$bundle") has no privacy manifest"
done
[[ "$(/usr/libexec/PlistBuddy -c 'Print :ITSAppUsesNonExemptEncryption' "$APP/Info.plist")" == "false" ]] \
  || fail "ITSAppUsesNonExemptEncryption isn't false"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionAttributes:RequestsOpenAccess' "$KEYBOARD/Info.plist")" == "true" ]] \
  || fail "The keyboard no longer requests Full Access; update the review notes in AppStore/"
echo "Archive OK: $ARCHIVE"

[[ "$MODE" == archive ]] && exit 0

step "Exporting for App Store Connect ($MODE)"
EXPORT_OPTIONS="$OUT/ExportOptions.plist"
DESTINATION=export
[[ "$MODE" == upload ]] && DESTINATION=upload
cat > "$EXPORT_OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$DESTINATION</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

AUTH=()
if [[ "$MODE" == upload ]]; then
  AUTH=(-authenticationKeyPath "$KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$EXPORT_OPTIONS" \
  -allowProvisioningUpdates \
  ${AUTH[@]+"${AUTH[@]}"}

if [[ "$MODE" == export ]]; then
  printf "\n\033[1;32m✓ %s\033[0m\n" "$(ls "$EXPORT_DIR"/*.ipa)"
else
  printf "\n\033[1;32m✓ Uploaded %s (%s). It shows in App Store Connect > TestFlight once Apple finishes processing, usually 10–30 minutes.\033[0m\n" \
    "$MARKETING_VERSION" "$BUILD_NUMBER"
fi
