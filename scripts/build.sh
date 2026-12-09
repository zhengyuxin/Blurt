#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$root/scripts/swiftpm-git:$PATH"
derived_data="${BLURT_DERIVED_DATA_PATH:-$root/build/DerivedData}"
case "$derived_data" in
  /*) ;;
  *) printf 'BLURT_DERIVED_DATA_PATH must be an absolute path.\n' >&2; exit 2 ;;
esac
application="$derived_data/Build/Products/Debug/Blurt.app"
processes="$(ps -axo pid=,comm=)"
if printf '%s\n' "$processes" | awk -v binary="$application/Contents/MacOS/Blurt" '
  { sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "", $0); if ($0 == binary) found = 1 }
  END { exit !found }
'; then
  printf 'Blurt is running from this output path. Quit it first, or use a different BLURT_DERIVED_DATA_PATH.\n' >&2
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
  build

printf '\nBuilt: %s\n' "$application"
printf 'The app was not launched. Open it explicitly to grant microphone access and prepare local speech assets.\n'
