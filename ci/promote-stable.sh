#!/usr/bin/env bash
# Make the tested beta the stable release: the SAME package files are copied (no rebuild),
# then main is fast-forwarded to the commit they were built from.
# Usage: ci/promote-stable.sh beta-X.Y.Z.N --yes      (only after Genor says so)
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
repo=GenorTG/samurai-repo
tag="${1:-}"
[ "${2:-}" = --yes ] && [[ "$tag" == beta-* ]] || { echo "usage: $0 beta-<version> --yes" >&2; exit 2; }
git fetch -q origin main "refs/tags/$tag:refs/tags/$tag"
git merge-base --is-ancestor origin/main "$tag" || { echo "error: main is not an ancestor of $tag" >&2; exit 1; }
gh release view x86_64-testing --repo "$repo" --json body -q .body | grep -qF "Built from $tag " ||
    { echo "error: the beta route no longer holds $tag (a newer beta was published)" >&2; exit 1; }
dir="$(mktemp -d "$root/build/promote.XXXXXX")"
mkdir "$dir/x86_64"
gh release download x86_64-testing --repo "$repo" --dir "$dir/x86_64"
cd "$dir/x86_64"
rm -f samurai-testing.*
for f in db files; do cp "samurai.$f" "samurai.$f.tar.gz"; cp "samurai.$f.sig" "samurai.$f.tar.gz.sig"; done
"$root/ci/publish-repo.sh" "$dir" x86_64
git -C "$root" push -q origin "$tag^{commit}:refs/heads/main"
echo "==> $tag is now stable"
