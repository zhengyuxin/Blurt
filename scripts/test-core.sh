#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$root/scripts/swiftpm-git:$PATH"
swift test --package-path "$root/Packages/BlurtCore" \
  -Xswiftc -enable-actor-data-race-checks "$@"
