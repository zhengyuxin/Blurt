#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
application="${1:?Pass the absolute path to a built Debug Blurt or BlurtLocalDebug app.}"
case "$application" in
  /*.app) ;;
  *) printf 'An absolute app path is required.\n' >&2; exit 2 ;;
esac
products="$(dirname "$application")"
derived_data="$(cd "$products/../../.." && pwd)"
packages="${BLURT_SOURCE_PACKAGES_PATH:-$root/build/QwenStorageFix/SourcePackages}"
output="$root/build/ClipboardOwnershipTests"
executable="$(/usr/bin/plutil -extract CFBundleExecutable raw -o - "$application/Contents/Info.plist")"
case "$executable" in
  Blurt) expected="--expect-sandbox" ;;
  BlurtLocal|BlurtLocalDebug) expected="--expect-local" ;;
  *) printf 'Unexpected app executable.\n' >&2; exit 2 ;;
esac
library="$application/Contents/MacOS/$executable.debug.dylib"
identity="$(codesign -dv --verbose=2 "$application" 2>&1 | sed -n 's/^Authority=//p' | head -n 1)"
if [[ ! -f "$library" || -z "$identity" ]]; then
  printf 'A development-signed Debug app with its debug library is required.\n' >&2
  exit 1
fi
mkdir -p "$output"
xcrun swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos26.5 \
  -I "$products" \
  -I "$packages/checkouts/mlx-swift/Source/Cmlx/include" \
  -I "$packages/checkouts/swift-numerics/Sources/_NumericsShims/include" \
  -Xcc -fmodule-map-file="$derived_data/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  "$root/scripts/tests/ClipboardOwnershipProbe.swift" "$library" \
  -Xlinker -rpath -Xlinker "$application/Contents/MacOS" \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
  -Xlinker "$root/scripts/tests/SettingsLayoutProbe.plist" \
  -o "$output/ClipboardOwnershipProbe"
codesign --force --sign "$identity" --identifier sea5star.Blurt.SettingsLayoutTests \
  --options runtime --entitlements "$root/scripts/tests/SettingsLayoutProbe.entitlements" \
  "$output/ClipboardOwnershipProbe"
BLURT_TESTING=1 "$output/ClipboardOwnershipProbe" "$expected"
if [[ "$executable" == BlurtLocal || "$executable" == BlurtLocalDebug ]]; then
  BLURT_TESTING=0 "$output/ClipboardOwnershipProbe" --application-rules
fi
