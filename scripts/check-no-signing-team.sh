#!/bin/bash
# Fails if an Apple Developer team ID is committed to the Xcode project.
# The team belongs in the git-ignored Configuration/Signing.local.xcconfig.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
project="$root/Blurt.xcodeproj/project.pbxproj"
if grep -nE 'DEVELOPMENT_TEAM = [A-Z0-9]+;' "$project"; then
  printf 'project.pbxproj contains DEVELOPMENT_TEAM. Xcode adds it when you pick a team in\n' >&2
  printf 'Signing & Capabilities; revert those lines and set the team in\n' >&2
  printf 'Configuration/Signing.local.xcconfig instead.\n' >&2
  exit 1
fi
if git -C "$root" ls-files --error-unmatch Configuration/Signing.local.xcconfig >/dev/null 2>&1; then
  printf 'Configuration/Signing.local.xcconfig must not be committed.\n' >&2
  exit 1
fi
printf 'No signing team is committed.\n'
