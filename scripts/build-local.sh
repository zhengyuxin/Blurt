#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "${1:-}" != "--confirm-local-nonsandbox" ]]; then
  printf 'This builds the explicitly approved local, non-sandboxed Insert edition.\n' >&2
  printf 'Hardened Runtime remains enabled. It does not launch, grant access or install helpers.\n' >&2
  printf 'Use --confirm-local-nonsandbox to build it.\n' >&2
  exit 2
fi
output="${BLURT_LOCAL_DERIVED_DATA_PATH:-$root/build/DefaultInsert}"
configuration="${BLURT_BUILD_CONFIGURATION:-Debug}"
case "$configuration" in
  Debug) product_name=BlurtLocalDebug; display_name="Blurt Local Debug" ;;
  Release) product_name=Blurt; display_name=Blurt ;;
  *) printf 'BLURT_BUILD_CONFIGURATION must be Debug or Release.\n' >&2; exit 2 ;;
esac
packages="${BLURT_SOURCE_PACKAGES_PATH:-$root/build/QwenStorageFix/SourcePackages}"
for path in "$output" "$packages"; do
  case "$path" in
    /*) ;;
    *) printf 'Build and package-cache paths must be absolute.\n' >&2; exit 2 ;;
  esac
done
application="$output/Build/Products/$configuration/$product_name.app"
if ps -axo comm= | grep -Fqx "$application/Contents/MacOS/$product_name"; then
  printf 'The local app is running from this output. Quit it before rebuilding.\n' >&2
  exit 1
fi
if [[ ! -d "$packages/checkouts/mlx-swift" ]]; then
  printf 'Set BLURT_SOURCE_PACKAGES_PATH to the pinned SourcePackages cache used by the normal build.\n' >&2
  exit 1
fi
# CI signs with a Developer ID certificate in a temporary keychain instead of the
# automatic Apple Development identity.
signing=()
# Command-line settings also reach package resource bundles, so the team is passed too.
if [[ -n "${BLURT_CODE_SIGN_IDENTITY:-}" ]]; then
  team="$(sed -n 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*\([A-Z0-9]*\).*/\1/p' \
    "$root/Configuration/Signing.local.xcconfig" 2>/dev/null | tail -1)"
  if [[ -z "$team" ]]; then
    printf 'BLURT_CODE_SIGN_IDENTITY needs DEVELOPMENT_TEAM in Configuration/Signing.local.xcconfig.\n' >&2
    exit 2
  fi
  signing=(CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$BLURT_CODE_SIGN_IDENTITY" "DEVELOPMENT_TEAM=$team")
fi
export PATH="$root/scripts/swiftpm-git:$PATH"
xcodebuild -quiet \
  -project "$root/Blurt.xcodeproj" -scheme Blurt -configuration "$configuration" \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$output" \
  -clonedSourcePackagesDirPath "$packages" \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -jobs 4 \
  ENABLE_CODE_COVERAGE=NO \
  BLURT_APP_SANDBOX=NO BLURT_PRODUCT_NAME="$product_name" \
  BLURT_COMPILATION_CONDITIONS=BLURT_LOCAL_INSERT \
  BLURT_DISPLAY_NAME="$display_name" \
  ${signing[@]+"${signing[@]}"} \
  build

codesign --verify --deep --strict "$application"
if ! /usr/libexec/PlistBuddy -c 'Print :NSAudioCaptureUsageDescription' \
  "$application/Contents/Info.plist" >/dev/null; then
  printf 'The built app is missing its system-audio permission disclosure.\n' >&2
  exit 1
fi
printf '\nBuilt: %s\n' "$application"
printf 'Local edition: App Sandbox OFF; Hardened Runtime ON. Normal build settings are unchanged.\n'
printf 'Quit other Blurt instances before opening it. Debug has a separate launch identity; Release keeps existing settings.\n'
if [[ "$configuration" == Release ]]; then
  printf 'Install the verified signed Release at ~/Applications/BlurtLocal.app before granting permissions; do not use a build-directory copy.\n'
fi
