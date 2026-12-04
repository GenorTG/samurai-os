#!/usr/bin/env bash
# Installs made before 2026-12-04 wrote snapper's root config from the stock
# template, so ALLOW_GROUPS was empty and `samurai snap list` (and the toolbox
# Snapshots page) answered "no permissions" for a normal wheel user. Snapper
# reads the config live, so adding the group needs no daemon restart.
set -euo pipefail
conf=/etc/snapper/configs/root
[ -f "$conf" ] || exit 0
grep -q '^ALLOW_GROUPS="wheel"' "$conf" && exit 0
if grep -q '^ALLOW_GROUPS=' "$conf"; then
    sed -i 's|^ALLOW_GROUPS=.*|ALLOW_GROUPS="wheel"|' "$conf"
else
    printf 'ALLOW_GROUPS="wheel"\n' >> "$conf"
fi
echo "snapper: wheel group may now list snapshots"
