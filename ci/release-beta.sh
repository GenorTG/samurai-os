#!/usr/bin/env bash
# Build the current beta branch commit, publish it to the beta route and tag it.
# Usage: ci/release-beta.sh
# Needs the signing subkey (docs/KEYS.md), docker, gh.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
repo=GenorTG/samurai-repo
base=https://github.com/$repo/releases/download
[ "$(git branch --show-current)" = beta ] || { echo "error: run from the beta branch" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "error: uncommitted changes" >&2; exit 1; }
git fetch -q origin beta
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/beta)" ] || { echo "error: push beta first" >&2; exit 1; }
python3 -m pytest -q tests/unit

# a clean tree of exactly this commit: editing the checkout cannot change the build
src="$root/build/beta-src"
[ -d "$src" ] || git worktree add -q --detach "$src" HEAD
git -C "$src" checkout -q --detach "$(git rev-parse HEAD)"
tag="beta-$(cat VERSION)"
SAMURAI_PUBLISHED_URL="$base/x86_64 $base/x86_64-testing" SAMURAI_SRCDEST="$root/build/srcdest" \
    "$src/ci/build-repo.sh" "$root/build/beta-repo"
"$src/ci/publish-repo.sh" "$root/build/beta-repo" x86_64-testing
git tag -f "$tag"
git push -qf origin "refs/tags/$tag"
gh release edit x86_64-testing --repo "$repo" --notes "Beta route. Built from $tag ($(git rev-parse HEAD)). Not tested by a person yet."
echo "==> $tag published to beta"
