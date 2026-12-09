#!/bin/bash
# Release Blurt: bump version, commit, tag, build, Developer ID sign, DMG, notarize, staple.
#
# Usage:
#   bash scripts/release.sh 1.2      start a new release 1.2 (one command does everything)
#   bash scripts/release.sh          (re)build the current version, e.g. after a failed run
#
# Options: --skip-build  --skip-notarize  --allow-dirty (only without a version argument)
#
# Environment:
#   BLURT_NOTARY_PROFILE            notarytool keychain profile (default: blurt-notary)
#   BLURT_NOTARY_KEY_PATH           App Store Connect API key (.p8); with BLURT_NOTARY_KEY_ID
#   BLURT_NOTARY_KEY_ID             and BLURT_NOTARY_ISSUER it replaces the keychain profile
#   BLURT_NOTARY_ISSUER             (used by the GitHub release workflow)
#   BLURT_SIGN_IDENTITY             Developer ID Application identity (SHA-1 or name);
#                                   default: the valid one for the app's team that expires last
#   BLURT_RELEASE_DERIVED_DATA_PATH absolute build output path (default: build/Release)
#
# Output: build/dist/<version>/Blurt-<version>.dmg, plus its SHA-256.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
skip_build=0 skip_notarize=0 allow_dirty=0 new_version=""
for arg in "$@"; do
  case "$arg" in
    [0-9]*)
      [[ "$arg" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || { printf 'Version must look like 1.2 or 1.2.3: %s\n' "$arg" >&2; exit 2; }
      new_version="$arg" ;;
    --skip-build) skip_build=1 ;;
    --skip-notarize) skip_notarize=1 ;;
    --allow-dirty) allow_dirty=1 ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$arg" >&2; exit 2 ;;
  esac
done

profile="${BLURT_NOTARY_PROFILE:-blurt-notary}"
if [[ -n "${BLURT_NOTARY_KEY_PATH:-}" ]]; then
  [[ -n "${BLURT_NOTARY_KEY_ID:-}" && -n "${BLURT_NOTARY_ISSUER:-}" ]] || \
    { printf 'BLURT_NOTARY_KEY_PATH needs BLURT_NOTARY_KEY_ID and BLURT_NOTARY_ISSUER.\n' >&2; exit 2; }
  notary_auth=(--key "$BLURT_NOTARY_KEY_PATH" --key-id "$BLURT_NOTARY_KEY_ID" --issuer "$BLURT_NOTARY_ISSUER")
  notary_label="API key $BLURT_NOTARY_KEY_ID"
else
  notary_auth=(--keychain-profile "$profile")
  notary_label="profile $profile"
fi
derived="${BLURT_RELEASE_DERIVED_DATA_PATH:-$root/build/Release}"
case "$derived" in /*) ;; *) printf 'BLURT_RELEASE_DERIVED_DATA_PATH must be absolute.\n' >&2; exit 2 ;; esac
built_app="$derived/Build/Products/Release/Blurt.app"

step() { printf '\n==> %s\n' "$*"; }
fail() { printf 'release: %s\n' "$*" >&2; exit 1; }

# --- New version: bump, commit, tag -----------------------------------------------
if [[ -n "$new_version" ]]; then
  step "Preparing Blurt $new_version"
  cd "$root"
  [[ $allow_dirty -eq 0 ]] || fail "--allow-dirty cannot be used when starting a new version"
  if [[ -n "$(git status --porcelain --untracked-files=normal | grep -v '^ M .*xcuserdata/' || true)" ]]; then
    git status --short
    fail "commit your changes first, then run this again"
  fi
  if git rev-parse -q --verify "refs/tags/v$new_version" >/dev/null; then
    fail "v$new_version was already released; pick a higher version"
  fi
  pbx="$root/Blurt.xcodeproj/project.pbxproj"
  current_version="$(sed -n 's/.*MARKETING_VERSION = \([^;]*\);.*/\1/p' "$pbx" | sort -u | tail -1)"
  [[ "$current_version" != "$new_version" ]] || fail "the project is already at $new_version"
  old_build="$(sed -n 's/.*CURRENT_PROJECT_VERSION = \([0-9]*\);.*/\1/p' "$pbx" | sort -n | tail -1)"
  new_build=$(( ${old_build:-0} + 1 ))
  sed -i '' -E "s/MARKETING_VERSION = [^;]+;/MARKETING_VERSION = $new_version;/; s/CURRENT_PROJECT_VERSION = [0-9]+;/CURRENT_PROJECT_VERSION = $new_build;/" "$pbx"
  git add "$pbx"
  git commit -q -m "chore: release $new_version ($new_build)"
  git tag -a "v$new_version" -m "Blurt $new_version"
  printf 'Version %s -> %s (build %s), committed and tagged v%s on %s\n' \
    "$current_version" "$new_version" "$new_build" "$new_version" "$(git branch --show-current)"
  skip_build=0
fi

# --- Source checks -----------------------------------------------------------
step "Checking source tree"
cd "$root"
if [[ -n "$(git status --porcelain --untracked-files=normal | grep -v '^ M .*xcuserdata/' || true)" ]]; then
  if [[ $allow_dirty -eq 1 ]]; then
    printf 'warning: working tree has uncommitted changes (--allow-dirty)\n'
  else
    git status --short
    fail "working tree is not clean; commit first or pass --allow-dirty"
  fi
fi
commit="$(git rev-parse --short HEAD)"

# --- Build -------------------------------------------------------------------
if [[ $skip_build -eq 0 ]]; then
  step "Building Release into $derived"
  BLURT_BUILD_CONFIGURATION=Release BLURT_LOCAL_DERIVED_DATA_PATH="$derived" \
    bash "$root/scripts/build-local.sh" --confirm-local-nonsandbox
fi
[[ -d "$built_app" ]] || fail "no built app at $built_app (run without --skip-build)"

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$built_app/Contents/Info.plist"; }
version="$(plist CFBundleShortVersionString)"
build_number="$(plist CFBundleVersion)"
team="$(codesign -dv "$built_app" 2>&1 | awk -F= '/^TeamIdentifier=/{print $2}')"
[[ -n "$team" && "$team" != "not set" ]] || fail "could not read the app's TeamIdentifier"
printf 'Blurt %s (%s), commit %s, team %s\n' "$version" "$build_number" "$commit" "$team"

tag="v$version"
if tag_commit="$(git rev-parse -q --verify "refs/tags/$tag^{commit}" 2>/dev/null)"; then
  [[ "$tag_commit" == "$(git rev-parse HEAD)" ]] || \
    printf 'warning: tag %s exists but does not point at HEAD (%s)\n' "$tag" "$commit"
else
  printf 'warning: no tag %s yet; create it with: git tag -a %s -m "Blurt %s"\n' "$tag" "$tag" "$version"
fi

# --- Signing identity --------------------------------------------------------
pick_identity() {
  local best="" best_end=0 hash end ts
  for hash in $(security find-identity -v -p codesigning \
      | awk -v t="($team)" '/Developer ID Application/ && index($0, t) {print $2}'); do
    end="$(security find-certificate -a -Z -p -c "Developer ID Application" \
      | awk -v h="$hash" '/SHA-1 hash:/{p=($3==h)} p&&/BEGIN CERT/{c=1} c&&p{print} /END CERT/{c=0}' \
      | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)"
    [[ -n "$end" ]] || continue
    ts="$(date -j -f '%b %d %T %Y %Z' "$end" +%s 2>/dev/null || echo 0)"
    if (( ts > best_end )); then best="$hash"; best_end=$ts; fi
  done
  printf '%s' "$best"
}
identity="${BLURT_SIGN_IDENTITY:-$(pick_identity)}"
[[ -n "$identity" ]] || fail "no valid Developer ID Application identity for team $team"
printf 'Signing identity: %s\n' "$identity"

# --- Sign the app ------------------------------------------------------------
dist="$root/build/dist/$version"
stage="$dist/stage"
app="$stage/Blurt.app"
dmg="$dist/Blurt-$version.dmg"
entitlements="$dist/entitlements.plist"

step "Preparing $dist"
rm -rf "$dist"
mkdir -p "$stage"
ditto "$built_app" "$app"

# Keep the build's entitlements, minus the debugging one notarization rejects.
codesign -d --entitlements - --xml "$built_app" > "$entitlements" 2>/dev/null
/usr/libexec/PlistBuddy -c 'Delete :com.apple.security.get-task-allow' "$entitlements" 2>/dev/null || true
printf 'Entitlements:\n'; plutil -p "$entitlements"

step "Signing nested code"
# Inside-out: frameworks, dylibs, plug-ins, helpers and resource bundles.
find "$app/Contents" -depth \( -name '*.framework' -o -name '*.dylib' -o -name '*.bundle' \
    -o -name '*.appex' -o -name '*.xpc' -o -name '*.app' \) -print0 \
  | while IFS= read -r -d '' item; do
      codesign --force --timestamp --options runtime --sign "$identity" "$item"
    done

step "Signing Blurt.app"
codesign --force --timestamp --options runtime --entitlements "$entitlements" \
  --sign "$identity" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
if codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -q get-task-allow; then
  fail "signed app still carries get-task-allow"
fi

# --- DMG ---------------------------------------------------------------------
step "Creating $dmg"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname "Blurt $version" -srcfolder "$stage" -format UDZO -ov "$dmg"
codesign --force --timestamp --sign "$identity" "$dmg"

# --- Notarize ----------------------------------------------------------------
if [[ $skip_notarize -eq 1 ]]; then
  printf '\nSkipped notarization (--skip-notarize): %s is signed but NOT notarized.\n' "$dmg"
  exit 0
fi

step "Notarizing with $notary_label (this usually takes a few minutes)"
result="$dist/notary-result.json"
xcrun notarytool submit "$dmg" "${notary_auth[@]}" --wait --output-format json > "$result" || true
cat "$result"; printf '\n'
submission="$(sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' "$result" | head -1)"
if ! grep -q '"status" *: *"Accepted"' "$result"; then
  if [[ -n "$submission" ]]; then
    xcrun notarytool log "$submission" "${notary_auth[@]}" "$dist/notary-log.json" || true
    printf 'Notary log: %s\n' "$dist/notary-log.json"
  fi
  fail "notarization was not accepted"
fi

step "Stapling and verifying"
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
spctl -a -t open --context context:primary-signature -vv "$dmg"

mount="$(mktemp -d /tmp/blurt-release.XXXXXX)"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$dmg"
trap 'hdiutil detach -quiet "$mount" 2>/dev/null || true' EXIT
spctl -a -t exec -vv "$mount/Blurt.app"
hdiutil detach -quiet "$mount"; trap - EXIT

sha="$(shasum -a 256 "$dmg" | awk '{print $1}')"
printf '%s  %s\n' "$sha" "$(basename "$dmg")" > "$dmg.sha256"

rm -rf "$stage"
printf '\nRelease ready: %s\n' "$dmg"
printf 'Blurt %s (%s) from %s, notarization %s\n' "$version" "$build_number" "$commit" "${submission:-?}"
printf 'SHA-256: %s\n' "$sha"
