#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Samurai Migrate as ONE file: a self-extracting `.run` made from the built samurai-migrate
# package. Download, make it executable (Dolphin: Properties > Permissions > "Is executable",
# or `chmod +x`), double-click or run it. `sudo ./samurai-migrate-….run` runs it as root.
#
#   ci/build-migrate-app.sh <samurai-migrate-*.pkg.tar.zst> <out-dir>
#
# Writes <out-dir>/samurai-migrate-<pkgver>-<pkgrel>-x86_64.run (+ .sha256):
#   a POSIX sh header (checks the host, unpacks to a private temp folder, runs, cleans up)
#   followed by a gzip tarball of
#     samurai-migrate/bin/samurai-migrate        the Qt app (finds lib/ beside it)
#     samurai-migrate/lib/samurai-migrate/       static `samurai` CLI + migrate-helper
# The release (ci/release-iso.sh --app) puts it into SHA256SUMS, which is signed.
#
# Why not an AppImage: it would bundle ~150 MB of Qt6, Kirigami and KDE Frameworks and still
# depend on the host's polkit agent and Plasma style; every Arch-based KDE system that can run
# this already has Qt6 and Kirigami. The header names the one pacman line when they are missing.
set -euo pipefail

pkg="$(realpath "${1:?samurai-migrate package}")"
out="$(realpath -m "${2:?output directory}")"
case "$(basename "$pkg")" in samurai-migrate-*.pkg.tar.zst) ;; *) echo "error: $pkg is not a samurai-migrate package" >&2; exit 2 ;; esac
ver="$(basename "$pkg" | sed -E 's/^samurai-migrate-(.*)-x86_64\.pkg\.tar\.zst$/\1/')"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/pkg" "$work/samurai-migrate/bin" "$work/samurai-migrate/lib" "$out"
tar -C "$work/pkg" -xf "$pkg"
root="$work/samurai-migrate"
install -m755 "$work/pkg/usr/bin/samurai-migrate" "$root/bin/samurai-migrate"
cp -a "$work/pkg/usr/lib/samurai-migrate" "$root/lib/"
install -m644 "$work/pkg/usr/share/licenses/samurai-migrate/LICENSE" "$root/LICENSE"
tar -C "$work" --owner=0 --group=0 --sort=name -czf "$work/payload.tar.gz" samurai-migrate

name="samurai-migrate-${ver}-x86_64.run"
{
    sed "s/@VERSION@/${ver}/" <<'HEADER'
#!/bin/sh
# Samurai Migrate @VERSION@: prepares a USB stick that moves this Arch-based system to
# Samurai OS, keeping your files. One file: run it as yourself (it asks for the administrator
# password only to scan root-only state and to write the stick), or with sudo.
# It writes nothing on this computer except ~/samurai-migrate/ and the stick you confirm.
# Options: --extract DIR (unpack only), --help.
set -eu
say() {
    printf '%s\n' "$*" >&2
    if [ ! -t 2 ] && command -v kdialog >/dev/null 2>&1 && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
        kdialog --title "Samurai Migrate" --error "$*" 2>/dev/null || true
    fi
}
line=$(awk '/^__SAMURAI_MIGRATE_PAYLOAD__$/ { print NR + 1; exit }' "$0")
unpack() { tail -n +"$line" "$0" | tar -xzf - -C "$1"; }
case "${1:-}" in
    --extract) mkdir -p "${2:?--extract DIR}"; unpack "$2"; echo "unpacked to $2/samurai-migrate"; exit 0 ;;
esac
[ "$(uname -m)" = x86_64 ] || { say "Samurai Migrate needs an x86_64 computer."; exit 1; }
[ -f /etc/arch-release ] || command -v pacman >/dev/null 2>&1 \
    || { say "Samurai Migrate runs on Arch-based systems (Arch, Garuda, EndeavourOS, CachyOS, Manjaro)."; exit 1; }
missing=""
for need in /usr/lib/libQt6Quick.so.6:qt6-declarative /usr/lib/qt6/qml/org/kde/kirigami:kirigami \
            /usr/lib/qt6/qml/org/kde/desktop:qqc2-desktop-style /usr/bin/pkexec:polkit \
            /usr/bin/mkfs.fat:dosfstools /usr/bin/mcopy:mtools /usr/bin/gpg:gnupg /usr/bin/curl:curl; do
    [ -e "${need%%:*}" ] || missing="$missing ${need##*:}"
done
if [ -n "$missing" ]; then
    say "Samurai Migrate needs these packages first:
    sudo pacman -S --needed$missing"
    exit 1
fi
base="${XDG_CACHE_HOME:-${HOME:-/tmp}/.cache}"
mkdir -p "$base" 2>/dev/null || base=/tmp
dir=$(mktemp -d "$base/samurai-migrate-run.XXXXXX")
trap 'rm -rf "$dir"' EXIT INT TERM HUP
unpack "$dir"
"$dir/samurai-migrate/bin/samurai-migrate" "$@"
exit $?
__SAMURAI_MIGRATE_PAYLOAD__
HEADER
    cat "$work/payload.tar.gz"
} > "$out/$name"
chmod 755 "$out/$name"
( cd "$out" && sha256sum "$name" > "$name.sha256" )
echo "$out/$name"
cat "$out/$name.sha256"
