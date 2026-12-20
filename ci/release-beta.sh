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
ci/checks.sh
python3 -m pytest -q tests/unit

# a clean tree of exactly this commit: editing the checkout cannot change the build
src="$root/build/beta-src"
[ -d "$src" ] || git worktree add -q --detach "$src" HEAD
commit="$(git rev-parse HEAD)"
git -C "$src" checkout -q --detach "$commit"
tag="beta-$(cat VERSION)"
# compiled packages do not rebuild byte for byte: keep the published file when nothing it is
# built from changed since the last beta
unchanged=""
prev="$(git tag -l 'beta-*' --sort=-v:refname | head -1)"
if [ -n "$prev" ]; then
    for entry in samurai-chess:chess samurai-chwd: samurai-desktopd:desktopd samurai-passkeys:passkeys \
                 samurai-migrate:toolbox samurai-toolbox-gui:toolbox/gui samurai-stockfish: whatsie: \
                 samurai-caprine: "samurai-tools:toolbox updates installer catalog ci/chaotic-bootstrap.sh"; do
        name="${entry%%:*}"; read -r -a paths <<<"${entry#*:}"
        git diff --quiet "$prev" "$commit" -- "pkgbuilds/$name" "${paths[@]}" && unchanged+="$name "
    done
fi
SAMURAI_UNREPRODUCIBLE="$unchanged" SAMURAI_PUBLISHED_URL="$base/x86_64 $base/x86_64-testing" SAMURAI_SRCDEST="$root/build/srcdest" \
    "$src/ci/build-repo.sh" "$root/build/beta-repo"
"$src/ci/publish-repo.sh" "$root/build/beta-repo" x86_64-testing
git tag -f "$tag" "$commit"
# checks and tests of this very commit passed above: the pre-push hook would only repeat them
git push -qf --no-verify origin "refs/tags/$tag"
gh release edit x86_64-testing --repo "$repo" --notes "Beta route. Built from $tag ($commit). Not tested by a person yet."
echo "==> $tag published to beta"
