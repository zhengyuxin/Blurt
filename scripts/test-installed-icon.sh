#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
swift "$root/scripts/tests/InstalledIconProbe.swift" "$@"
