#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$root/scripts/swiftpm-git:$PATH"
derived_data="$root/build/TeamsProbe"
application="$derived_data/Build/Products/Debug/BlurtTeamsProbe.app"
processes="$(ps -axo pid=,comm=)"
if printf '%s\n' "$processes" | awk -v binary="$application/Contents/MacOS/BlurtTeamsProbe" '
  { sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "", $0); if ($0 == binary) found = 1 }
  END { exit !found }
'; then
  printf 'The Teams probe is running. Quit it before rebuilding this separate artifact.\n' >&2
  exit 1
fi

"$root/scripts/resolve-packages.sh" "$derived_data/SourcePackages"

xcodebuild -quiet \
  -project "$root/Blurt.xcodeproj" \
  -scheme Blurt \
  -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$derived_data" \
  -clonedSourcePackagesDirPath "$derived_data/SourcePackages" \
  -jobs 4 \
  BLURT_PRODUCT_NAME=BlurtTeamsProbe \
  BLURT_PRODUCT_BUNDLE_IDENTIFIER=sea5star.Blurt.TeamsProbe \
  BLURT_COMPILATION_CONDITIONS=BLURT_TEAMS_PROBE \
  BLURT_APP_SANDBOX=NO \
  BLURT_AUDIO_INPUT=NO \
  BLURT_USER_SELECTED_FILES= \
  BLURT_CODE_SIGN_ENTITLEMENTS=Configuration/BlurtTeamsProbe.entitlements \
  build

printf '\nRead-only experimental app: %s\n' "$application"
printf 'Not launched. This separate bundle requires its own explicit Accessibility permission.\n'
