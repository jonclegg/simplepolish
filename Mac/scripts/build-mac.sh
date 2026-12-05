#!/usr/bin/env bash
# Generates the project, builds Release, and installs into /Applications.
# Usage: ./scripts/build-mac.sh [--launch]
set -euo pipefail
cd "$(dirname "$0")/.."

LAUNCH=false
[[ "${1:-}" == "--launch" ]] && LAUNCH=true

# Stamp the version so the menu bar menu says which build is installed: the
# last Mac release tag (`mac-v1.2.3`; the repo's iPhone app owns plain tags), and the commit count as the build number (the same number
# release-macos.sh uses), so every new commit installs as a visibly new build.
RELEASE_TAG="$(git describe --tags --abbrev=0 --match 'mac-v[0-9]*')" \
  || { echo "No release tag found to version this build from. Run: git fetch --tags"; exit 1; }
MARKETING_VERSION="${RELEASE_TAG#mac-v}"
BUILD_NUMBER="$(git rev-list --count HEAD)"
echo "Building $MARKETING_VERSION ($BUILD_NUMBER)"

xcodegen generate

xcodebuild \
  -project SimplePolish.xcodeproj \
  -scheme SimplePolish \
  -configuration Release \
  -derivedDataPath build/DerivedData \
  -destination 'platform=macOS' \
  MARKETING_VERSION="$MARKETING_VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  build

APP="build/DerivedData/Build/Products/Release/SimplePolish.app"
[[ -d "$APP" ]] || { echo "Build product not found at $APP"; exit 1; }

pkill -x "SimplePolish" 2>/dev/null || true
sleep 1
rm -rf "/Applications/SimplePolish.app"
cp -R "$APP" /Applications/
echo "Installed /Applications/SimplePolish.app"

codesign --verify --strict "/Applications/SimplePolish.app"

# An `$LAUNCH && open ...` one-liner here would make the no-flag invocation
# exit 1, because `false` would be the last command the script ran.
if [[ "$LAUNCH" == true ]]; then
  open "/Applications/SimplePolish.app"
fi
