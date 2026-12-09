#!/bin/bash
# Publish a snapshot of a private branch to the public history.
#
# The public repository has its own, unrelated history. This script makes the
# local `public` branch's next commit contain exactly the tree of SOURCE
# (default: main), after checking that tree for material that must stay private.
# It never checks out a branch, changes the working tree or pushes.
#
#   bash scripts/sync-public.sh "Release 1.2: Fast mode and vocabulary packs" [SOURCE]
#
# Private patterns (team IDs, personal paths, internal hosts) are read from
# .public-denylist in the repository root: one extended regex per line, '#' for
# comments. Paths that stay private (local tooling, internal notes) are listed in
# .public-exclude, one path per line, and are left out of the public tree. Both
# files are git-ignored so their contents stay private.
#
# Environment:
#   BLURT_PUBLIC_BRANCH   local public branch (default: public)
#   BLURT_PUBLIC_REMOTE   remote shown in the push hint (default: github)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
message="${1:-}"
source_ref="${2:-main}"
public="${BLURT_PUBLIC_BRANCH:-public}"
remote="${BLURT_PUBLIC_REMOTE:-github}"
denylist="$root/.public-denylist"
excludes="$root/.public-exclude"

fail() { printf 'sync-public: %s\n' "$*" >&2; exit 1; }

[[ -n "$message" ]] || fail 'usage: sync-public.sh "<release message>" [SOURCE]'
git rev-parse --verify -q "$source_ref^{commit}" >/dev/null || fail "unknown source '$source_ref'"
git rev-parse --verify -q "refs/heads/$public" >/dev/null || fail "no local branch '$public'"
[[ "$(git branch --show-current)" != "$public" ]] || fail "switch away from '$public' first"

tree="$(git rev-parse "$source_ref^{tree}")"
if [[ -f "$excludes" ]]; then
  paths=()
  while IFS= read -r line; do
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] || paths+=("$line")
  done < "$excludes"
  if (( ${#paths[@]} )); then
    index="$(mktemp)"
    trap 'rm -f "$index"' EXIT
    GIT_INDEX_FILE="$index" git read-tree "$tree"
    GIT_INDEX_FILE="$index" git rm -r -q --cached --ignore-unmatch -- "${paths[@]}"
    tree="$(GIT_INDEX_FILE="$index" git write-tree)"
  fi
else
  printf 'warning: %s not found; no paths are excluded.\n' "$excludes" >&2
fi
if [[ "$tree" == "$(git rev-parse "$public^{tree}")" ]]; then
  printf "'%s' already matches %s; nothing to publish.\n" "$public" "$source_ref"
  exit 0
fi

# 1. Generic credentials, in any tracked text file.
secrets='(sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|xox[abpr]-[A-Za-z0-9-]{10,}|AIza[0-9A-Za-z_-]{30,}|-----BEGIN [A-Z ]*PRIVATE KEY)'
if git grep -I -n -E "$secrets" "$tree" -- .; then
  fail 'credential-like strings found above; remove them before publishing.'
fi

# 2. Signing team and local signing file.
if git grep -n -E 'DEVELOPMENT_TEAM = [A-Z0-9]+;' "$tree" -- Blurt.xcodeproj/project.pbxproj; then
  fail 'project.pbxproj contains DEVELOPMENT_TEAM; move it to Configuration/Signing.local.xcconfig.'
fi
if git cat-file -e "$tree:Configuration/Signing.local.xcconfig" 2>/dev/null; then
  fail 'Configuration/Signing.local.xcconfig is committed; untrack it.'
fi
if git ls-tree -r --name-only "$tree" | grep -E '(^|/)xcuserdata/|\.xcuserstate$|(^|/)\.DS_Store$'; then
  fail 'per-user files are tracked (listed above).'
fi

# 3. Private patterns.
if [[ -f "$denylist" ]]; then
  patterns="$(grep -v -E '^[[:space:]]*(#|$)' "$denylist" || true)"
  if [[ -n "$patterns" ]] && git grep -I -n -E -f <(printf '%s\n' "$patterns") "$tree" -- .; then
    fail 'private patterns from .public-denylist found above.'
  fi
else
  printf 'warning: %s not found; only generic checks ran.\n' "$denylist" >&2
fi

commit="$(git commit-tree "$tree" -p "$public" -m "$message")"
git update-ref "refs/heads/$public" "$commit" "$(git rev-parse "$public")"
printf 'Created %s on %s from %s:\n' "$(git rev-parse --short "$commit")" "$public" "$source_ref"
git diff --stat "$public^" "$public" | tail -n 1
printf '\nReview with:  git show --stat %s\nPublish with: git push %s %s:main\n' "$public" "$remote" "$public"
