#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Samurai OS contributors
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Samurai Migrate without installing: a tarball made from the built samurai-migrate package.
#
#   ci/build-migrate-app.sh <samurai-migrate-*.pkg.tar.zst> <out-dir>
#
# Writes <out-dir>/samurai-migrate-<pkgver>-<pkgrel>-x86_64.tar.gz holding
#   samurai-migrate/run                       starts the app (as you, or with sudo)
#   samurai-migrate/bin/samurai-migrate        the Qt app (finds lib/ beside it)
#   samurai-migrate/lib/samurai-migrate/       static `samurai` CLI + migrate-helper
#   samurai-migrate/README.txt
# The release (ci/release-iso.sh --app) puts it into SHA256SUMS, which is signed.
#
# Why not an AppImage: it would bundle ~150 MB of Qt6, Kirigami and KDE Frameworks and still
# depend on the host's polkit agent and Plasma style; every Arch-based KDE system that can run
# this already has Qt6 and Kirigami (the README names the one pacman line for other desktops).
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
cat > "$root/run" <<'RUN'
#!/bin/sh
# Samurai Migrate, unpacked. Run it as yourself (it asks for the administrator password only
# to scan root-only state and to write the stick), or with sudo.
here=$(dirname "$(readlink -f "$0")")
exec "$here/bin/samurai-migrate" "$@"
RUN
chmod 755 "$root/run"
cat > "$root/README.txt" <<TXT
Samurai Migrate ${ver} - prepare a USB stick that moves this computer to Samurai OS.

Start:   ./run            (or: sudo ./run)
Needs:   an Arch-based system with KDE Plasma 6 (Qt6, Kirigami, qqc2-desktop-style, polkit).
         Other desktops: sudo pacman -S --needed kirigami qqc2-desktop-style polkit
Writes:  only the USB stick you pick, after you confirm. Your answers and the downloaded
         Samurai OS image go to ~/samurai-migrate/.
Check:   sha256sum -c --ignore-missing SHA256SUMS ; gpg --verify SHA256SUMS.sig SHA256SUMS
Docs:    https://github.com/GenorTG/samurai-os/blob/main/docs/MIGRATION.md
TXT
name="samurai-migrate-${ver}-x86_64.tar.gz"
tar -C "$work" --owner=0 --group=0 --sort=name -czf "$out/$name" samurai-migrate
( cd "$out" && sha256sum "$name" > "$name.sha256" )
echo "$out/$name"
cat "$out/$name.sha256"
