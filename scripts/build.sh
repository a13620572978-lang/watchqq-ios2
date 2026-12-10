#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
xcodegen generate
xcodebuild -scheme WatchQQ -project WatchQQ.xcodeproj \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$work/WatchQQ.xcarchive" CODE_SIGNING_ALLOWED=NO archive
app="$work/WatchQQ.xcarchive/Products/Applications/WatchQQ.app"
watch="$app/Watch/WatchQQWatch.app"
check_platform() {
  local bundle="$1" platform="$2" binary
  binary="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$bundle/Info.plist")"
  test -x "$bundle/$binary"
  test "$(plutil -extract DTPlatformName raw "$bundle/Info.plist")" = "$platform"
}
check_platform "$app" iphoneos
check_platform "$watch" watchos
test "$(plutil -extract WKCompanionAppBundleIdentifier raw "$watch/Info.plist")" = "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"
mkdir -p "$work/Payload" dist
ditto "$app" "$work/Payload/WatchQQ.app"
ditto -c -k --keepParent --norsrc "$work/Payload" "$work/WatchQQ-unsigned.ipa"
unzip -tq "$work/WatchQQ-unsigned.ipa"
mv "$work/WatchQQ-unsigned.ipa" dist/
echo "done: dist/WatchQQ-unsigned.ipa"
