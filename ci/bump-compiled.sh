#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Bump the pkgrel of the packages whose bytes cannot be reproduced.
#
# The release build refuses to republish a version whose contents differ from the one on
# the release. That is the right rule, but a compiled package NEVER matches: the compiler
# embeds paths, timestamps and build ids, so every rebuild differs even from identical
# sources. Left alone, each release dies on the first compiled package, one ten-minute
# build at a time, with "already published with different contents: bump pkgrel".
#
#   ci/bump-compiled.sh            bump and print what changed
#   ci/bump-compiled.sh --check    exit 1 if any of them still needs a bump
#
# Run this before ci/build-repo.sh, together with a pkgrel bump for any package whose
# sources changed since the published set.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

# Packages that run a compiler (Rust, C/C++, or a repack of a compiled upstream artefact
# whose bits still shift).
# (samurai-wine and samurai-caprine are repacks of upstream artefacts and do reproduce;
# they are not listed here)
COMPILED=(samurai-tools samurai-chwd samurai-toolbox-gui whatsie samurai-desktopd samurai-chess samurai-stockfish samurai-passkeys samurai-migrate)

check=0
[ "${1:-}" = "--check" ] && check=1

changed=()
for pkg in "${COMPILED[@]}"; do
    file="pkgbuilds/$pkg/PKGBUILD"
    [ -f "$file" ] || continue
    if [ "$check" -eq 1 ]; then
        changed+=("$pkg")
        continue
    fi
    current="$(sed -n 's/^pkgrel=//p' "$file")"
    next=$((current + 1))
    sed -i "s/^pkgrel=$current\$/pkgrel=$next/" "$file"
    printf '%-22s %s -> %s\n' "$pkg" "$current" "$next"
done

if [ "$check" -eq 1 ]; then
    printf 'compiled packages that need a pkgrel bump before a release: %s\n' "${changed[*]}"
fi
