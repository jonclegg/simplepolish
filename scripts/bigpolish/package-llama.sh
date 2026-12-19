#!/bin/bash
# Repackages llama.cpp's own Apple release for the app: its iPhone and Mac
# libraries unchanged, plus an empty iOS Simulator placeholder that carries the
# same headers. The release has no Simulator library, and without one the
# Simulator can't build the app at all. Big Polish is compiled out of Simulator
# builds (`#if canImport(llama) && !targetEnvironment(simulator)`), so nothing
# calls into the placeholder.
#
# Usage: scripts/bigpolish/package-llama.sh TAG SHA256_OF_RELEASE_ZIP OUT_DIR
# Prints the new zip's SwiftPM checksum; upload the zip to
# s3://whisper-polish-models-423173602168/frameworks/ (served by d36t08oi3ecji2.cloudfront.net).
set -euo pipefail
tag=$1 expected=$2 out=$3
work=$(mktemp -d)
curl -sL -o "$work/release.zip" "https://github.com/ggml-org/llama.cpp/releases/download/$tag/llama-$tag-xcframework.zip"
[[ $(shasum -a 256 "$work/release.zip" | cut -d' ' -f1) == "$expected" ]] || { echo "release zip checksum mismatch" >&2; exit 1; }
unzip -q "$work/release.zip" -d "$work/release"
release=$work/release/build-apple/llama.xcframework

placeholder=$work/simulator/llama.framework
mkdir -p "$placeholder"
cp -R "$release/ios-arm64/llama.framework/Headers" "$release/ios-arm64/llama.framework/Modules" "$placeholder/"
sed -e 's|<string>iPhoneOS</string>|<string>iPhoneSimulator</string>|' -e 's|iphoneos|iphonesimulator|g' \
  "$release/ios-arm64/llama.framework/Info.plist" > "$placeholder/Info.plist"
echo 'int llama_simulator_placeholder;' > "$work/placeholder.c"
xcrun -sdk iphonesimulator clang -dynamiclib -target arm64-apple-ios16.4-simulator \
  -install_name @rpath/llama.framework/llama "$work/placeholder.c" -o "$work/arm64"
xcrun -sdk iphonesimulator clang -dynamiclib -target x86_64-apple-ios16.4-simulator \
  -install_name @rpath/llama.framework/llama "$work/placeholder.c" -o "$work/x86_64"
lipo -create "$work/arm64" "$work/x86_64" -output "$placeholder/llama"

mkdir -p "$out"
rm -rf "$out/llama.xcframework"
xcodebuild -create-xcframework \
  -framework "$release/ios-arm64/llama.framework" \
  -framework "$release/macos-arm64_x86_64/llama.framework" \
  -framework "$placeholder" \
  -output "$out/llama.xcframework" > /dev/null
(cd "$out" && rm -f "llama-$tag-ios-simplaceholder.xcframework.zip" && zip -qry "llama-$tag-ios-simplaceholder.xcframework.zip" llama.xcframework)
rm -rf "$work"
echo "$out/llama-$tag-ios-simplaceholder.xcframework.zip"
swift package compute-checksum "$out/llama-$tag-ios-simplaceholder.xcframework.zip"
