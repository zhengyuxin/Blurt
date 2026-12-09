#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cache="${1:?Supply an absolute SourcePackages directory}"
case "$cache" in
  /*) ;;
  *) printf 'SourcePackages must be an absolute path.\n' >&2; exit 2 ;;
esac
export PATH="$root/scripts/swiftpm-git:$PATH"
export BLURT_SWIFTPM_REPOSITORY_DIRECTORY="$cache/repositories"
mkdir -p "$cache"
if ! swift package --package-path "$root/Packages/BlurtCore" --scratch-path "$cache" resolve >"$cache/resolve.log" 2>&1; then
  cat "$cache/resolve.log" >&2
  exit 1
fi
python3 "$root/scripts/prepare-swiftpm-cache.py" "$cache" "$root/Packages/BlurtCore/Package.resolved"
