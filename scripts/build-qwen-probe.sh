#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$root/scripts/swiftpm-git:$PATH"
derived_data="${BLURT_QWEN_PROBE_DERIVED_DATA_PATH:-$root/build/QwenProbe}"
case "$derived_data" in
  /*) ;;
  *) printf 'BLURT_QWEN_PROBE_DERIVED_DATA_PATH must be an absolute path.\n' >&2; exit 2 ;;
esac
binary="$derived_data/Build/Products/Debug/BlurtQwenProbe"
processes="$(ps -axo pid=,comm=)"
if printf '%s\n' "$processes" | awk -v binary="$binary" '
  { sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "", $0); if ($0 == binary) found = 1 }
  END { exit !found }
'; then
  printf 'The Qwen probe is running from this path. Wait for it to finish before rebuilding.\n' >&2
  exit 1
fi

"$root/scripts/resolve-packages.sh" "$derived_data/SourcePackages"

cd "$root/Packages/BlurtCore"
xcodebuild -quiet \
  -scheme BlurtQwenProbe \
  -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$derived_data" \
  -clonedSourcePackagesDirPath "$derived_data/SourcePackages" \
  -jobs 4 \
  build

printf '\nHeadless Qwen validation tool: %s\n' "$binary"
printf 'Built with Xcode for Metal resources. Not executed; the probe requires already-prepared local files.\n'
