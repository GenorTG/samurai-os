#!/usr/bin/env bash
# One-time: put a system that does not have `samurai channel` yet on the beta route.
#   curl -fsSLO https://raw.githubusercontent.com/GenorTG/samurai-os/beta/scripts/enable-beta.sh && bash enable-beta.sh
set -euo pipefail
[ "$(id -u)" -eq 0 ] || exec sudo -- bash "$(readlink -f "$0")" "$@"
grep -q '^\[samurai\]' /etc/pacman.conf || { echo "this is not a Samurai OS system" >&2; exit 1; }
if ! grep -q '^\[samurai-testing\]' /etc/pacman.conf; then
    cp -p /etc/pacman.conf /etc/pacman.conf.samurai-bak
    sed -i 's|^\[samurai\]$|[samurai-testing]\nSigLevel = Required DatabaseRequired\nInclude = /etc/pacman.d/samurai-testing-mirrorlist\n\n[samurai]|' /etc/pacman.conf
fi
# files copied onto test laptops by hand before they were packaged
exec pacman -Syu --overwrite 'usr/share/plasma/plasmoids/org.samurai.*'
