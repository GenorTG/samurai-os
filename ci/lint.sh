#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Lint of everything the desktop ships: shellcheck (warnings and worse) on every shell script,
# qmllint on every QML file. Runs in a throwaway Arch container; the host has neither.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
docker run --rm -i -v "$PWD":/w:ro -w /w archlinux:base-devel bash -s <<'EOS'
pacman -Syu --noconfirm >/dev/null 2>&1 && pacman -S --noconfirm --needed shellcheck qt6-declarative git >/dev/null 2>&1 || exit 90
git config --global --add safe.directory /w
fail=0
mapfile -t shells < <(git ls-files | while read -r f; do
    [ -f "$f" ] && head -c 40 "$f" | head -n1 | grep -qE '^#!.*(/| )(ba)?sh( |$)' && echo "$f"
done)
echo "shellcheck: ${#shells[@]} files"
shellcheck -S warning -f gcc "${shells[@]}" || fail=1
mapfile -t qml < <(git ls-files '*.qml')
echo "qmllint: ${#qml[@]} files"
# Plasma and Kirigami are not installed here, so only real errors (syntax) count
for f in "${qml[@]}"; do
    out=$(/usr/lib/qt6/bin/qmllint "$f" 2>&1) || { echo "$f"; echo "$out" | grep -E "Error|error" | head -5; fail=1; }
done
exit $fail
EOS
