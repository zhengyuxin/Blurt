#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
derived_data="${BLURT_SETTINGS_BUILD_PATH:-$root/build/SettingsLayout}"
case "$derived_data" in
  /*) ;;
  *) printf 'BLURT_SETTINGS_BUILD_PATH must be an absolute path.\n' >&2; exit 2 ;;
esac
products="$derived_data/Build/Products/Debug"
packages="${BLURT_SETTINGS_PACKAGES_PATH:-$derived_data/SourcePackages}"
name="${BLURT_SETTINGS_APP_NAME:-Blurt}"
case "$name" in
  Blurt|BlurtLocal|BlurtLocalDebug) ;;
  *) printf 'BLURT_SETTINGS_APP_NAME must be Blurt, BlurtLocal or BlurtLocalDebug.\n' >&2; exit 2 ;;
esac
application="$products/$name.app"
library="$application/Contents/MacOS/$name.debug.dylib"
fixtures="$root/scripts/tests"
output="$root/build/SettingsLayoutTests"
if [ ! -f "$library" ]; then
  printf 'Build the Debug app at %s before running this probe.\n' "$application" >&2
  exit 1
fi
if [ ! -f "$packages/checkouts/mlx-swift/Source/Cmlx/include/module.modulemap" ] \
  || [ ! -f "$packages/checkouts/swift-numerics/Sources/_NumericsShims/include/module.modulemap" ]; then
  printf 'Set BLURT_SETTINGS_PACKAGES_PATH to the SourcePackages directory used for this build.\n' >&2
  exit 1
fi
identity="$(codesign -dv --verbose=2 "$application" 2>&1 | sed -n 's/^Authority=//p' | head -n 1)"
if [ -z "$identity" ]; then
  printf 'The app needs a development signing identity for the isolated probe.\n' >&2
  exit 1
fi
mkdir -p "$output"

swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos26.5 \
  -I "$products" -I "$derived_data/Build/Intermediates.noindex/GeneratedModuleMaps" \
  -I "$packages/checkouts/mlx-swift/Source/Cmlx/include" \
  -I "$packages/checkouts/swift-numerics/Sources/_NumericsShims/include" \
  -Xcc -fmodule-map-file="$derived_data/Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap" \
  "$fixtures/SettingsLayoutProbe.swift" "$library" \
  -Xlinker -rpath -Xlinker "$application/Contents/MacOS" \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
  -Xlinker "$fixtures/SettingsLayoutProbe.plist" \
  -o "$output/SettingsLayoutProbe"

codesign --force --sign "$identity" --identifier sea5star.Blurt.SettingsLayoutTests \
  --options runtime --entitlements "$fixtures/SettingsLayoutProbe.entitlements" \
  "$output/SettingsLayoutProbe"
if [[ "${1:-}" == "--permission-guide" || "${1:-}" == "--meeting-dock" || "${1:-}" == "--meeting-session" || "${1:-}" == "--meeting-scroll" || "${1:-}" == "--vocabulary-packs" || "${1:-}" == "--vocabulary-selection" ]]; then
  BLURT_TESTING=1 "$output/SettingsLayoutProbe" "$1"
  exit
fi
BLURT_TESTING=0 "$output/SettingsLayoutProbe" --preferences
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --geometry
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --background-startup
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --model-discovery
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --vocabulary-context-budget
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --vocabulary-packs
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --vocabulary-selection
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --history-generated
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --shortcuts
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --dictation-close
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --application-switch
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --dictation-window-size
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --dictation-targets
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --waveforms
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --waveform-motion
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --settings-presentation
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --startup-timing
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --meeting-session
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --meeting-scroll
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --meeting-menu
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --meeting-dock
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --continuous-speech-guard
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --permission-guide
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --original-fast-path
BLURT_TESTING=1 "$output/SettingsLayoutProbe" --responsiveness
cases=("$@")
if [ "${#cases[@]}" -eq 0 ]; then
  cases=(standalone minimum main-settings-entry dark error notice info-default appearance appearance-keep-open output \
    settings-title-shortcuts settings-title-speech settings-title-translation \
    settings-title-output settings-title-appearance settings-title-permissions \
    settings-title-translation-dark \
    dictate-compact dictate-compact-cloud dictate-compact-dark selected-model-compact \
    dictate-shortcut-placement dictate-shortcut-placement-long \
    shortcut-summary-enabled shortcut-summary-off shortcut-summary-empty \
    dictation-target-bound dictation-target-blocked dictation-target-copy dictation-target-none dictation-target-dark \
    dictation-popup-minimal dictation-popup-error dictation-popup-dark \
    dictation-popup-start-blocked dictation-popup-start-protected \
    recording-compact recording-compact-empty recording-compact-warning recording-compact-dark recording-compact-processing \
    recognition-apple recognition-qwen06 recognition-qwen17 privacy services services-minimum services-enabled services-alignment bilingual \
    compact-review compact-review-long compact-review-dark polish-switch-on polish-switch-off original-first \
    default-insertion-english default-insertion-chinese default-insertion-original \
    app-output-defaults output-actions-alignment waveform-settings waveforms waveforms-dark waveforms-silent waveforms-strong waveforms-timeline \
    stream-preview stream-unfinished history-versions history-legacy meeting-session meeting-session-minimum meeting-session-dark meeting-session-processed \
    meeting-export-txt meeting-export-md meeting-export-srt meeting-export-srt-dark meeting-export-partial \
    shortcuts shortcuts-toggle shortcuts-multiple shortcuts-fast shortcuts-fast-minimum shortcuts-fast-dark shortcuts-fast-instant \
    startup-timing-key startup-timing-button startup-timing-pending startup-timing-unavailable startup-timing-dark \
    application-rule-rows application-default-rows application-copy-default-rows \
    application-rules-collapsed application-rules-expanded application-rules-expanded-minimum application-rules-expanded-dark)
fi
for fixture in "${cases[@]}"; do
  BLURT_TESTING=1 "$output/SettingsLayoutProbe" "$fixture" > "$output/$fixture.png"
done
