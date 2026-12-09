#!/bin/bash
set -euo pipefail

application="$HOME/Applications/BlurtLocal.app"
if [[ ! -d "$application" ]]; then
  printf 'Install the verified Release at %s first.\n' "$application" >&2
  exit 1
fi
identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$application/Contents/Info.plist")"
if [[ "$identifier" != sea5star.Blurt ]]; then
  printf 'The installed bundle is not the Blurt Release identity.\n' >&2
  exit 1
fi
codesign --verify --deep --strict "$application"

# ditto preserves the original bundle-directory date. IconServices can keep
# the old placeholder even when Info.plist and AppIcon.icns are now correct.
# A forced registration alone did not fix that state; change the directory
# timestamp first. Touching the outer directory preserves the signed contents.
touch "$application"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
  -f "$application"
codesign --verify --deep --strict "$application"
printf 'Refreshed the installed Blurt icon registration: %s\n' "$application"
printf 'An already-open System Settings window may need a normal quit and reopen to reload its cached icon.\n'
