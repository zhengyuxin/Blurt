#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
output="$root/build/SandboxStorageTests"
sources="$root/Packages/BlurtCore/Sources/BlurtCore"
fixtures="$root/scripts/tests"
mkdir -p "$output"

swiftc -swift-version 6 -parse-as-library \
  "$sources/QwenModelDefinition.swift" \
  "$sources/QwenModelFileSystem.swift" \
  "$sources/QwenModelDownloader.swift" \
  "$sources/QwenModelStore.swift" \
  "$fixtures/QwenSandboxStorageProbe.swift" \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
  -Xlinker "$fixtures/QwenSandboxStorageProbe.plist" \
  -o "$output/QwenSandboxStorageProbe"

codesign --force --sign - --identifier sea5star.Blurt.StorageTests --options runtime \
  --entitlements "$fixtures/QwenSandboxStorageProbe.entitlements" \
  "$output/QwenSandboxStorageProbe"
"$output/QwenSandboxStorageProbe"
