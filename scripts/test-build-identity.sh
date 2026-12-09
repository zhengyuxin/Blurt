#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "${1:-}" == "--release-app" ]]; then
  application="${2:?Provide the built Release app path.}"
  plist="$application/Contents/Info.plist"
  for key in CFBundleName CFBundleDisplayName CFBundleExecutable; do
    value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist")"
    if [[ "$value" != Blurt ]]; then
      printf 'Release %s must be Blurt, found: %s\n' "$key" "$value" >&2
      exit 1
    fi
  done
  if [[ "$(basename "$application")" != Blurt.app \
    || "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" != sea5star.Blurt \
    || ! -x "$application/Contents/MacOS/Blurt" \
    || -e "$application/Contents/MacOS/Blurt.debug.dylib" ]]; then
    printf 'Expected a Blurt.app Release with the existing sea5star.Blurt identity.\n' >&2
    exit 1
  fi
  codesign --verify --deep --strict "$application"
  printf 'Release artifact: Blurt.app; display name and executable: Blurt; identity: sea5star.Blurt.\n'
  exit
fi
packages="${BLURT_SOURCE_PACKAGES_PATH:-$root/build/QwenStorageFix/SourcePackages}"
identifiers=()
names=()
for configuration in Debug Release; do
  settings="$(xcodebuild -quiet -project "$root/Blurt.xcodeproj" -scheme Blurt \
    -configuration "$configuration" -destination 'platform=macOS,arch=arm64' \
    -clonedSourcePackagesDirPath "$packages" \
    -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
    -showBuildSettings)"
  identifiers+=("$(printf '%s\n' "$settings" | awk '$1 == "PRODUCT_BUNDLE_IDENTIFIER" { print $3 }')")
  names+=("$(printf '%s\n' "$settings" | sed -n 's/^[[:space:]]*INFOPLIST_KEY_CFBundleDisplayName = //p')")
done
if [[ -z "${identifiers[0]}" || -z "${names[0]}" \
   || "${identifiers[0]}" == "${identifiers[1]}" \
   || "${names[0]}" == "${names[1]}" ]]; then
  printf 'Debug must have a distinct launch identity and visible name from Release.\n' >&2
  exit 1
fi
if [[ "${identifiers[1]}" != sea5star.Blurt ]]; then
  printf 'Release identity must remain sea5star.Blurt to preserve existing settings and access.\n' >&2
  exit 1
fi
printf 'Build identities are separate: Debug=%s; Release=%s.\n' "${identifiers[0]}" "${identifiers[1]}"
