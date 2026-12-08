#!/usr/bin/env bash
# Round trip of `samurai migrate export` -> `import` between two fresh Arch containers
# (no systemd: units are checked as files). Usage: tests/migrate/container_roundtrip.sh <samurai binary>
set -euo pipefail
BIN=$(readlink -f "$1"); W=$(mktemp -d); trap 'docker run --rm -v "$W":/w alpine rm -rf /w/* >/dev/null 2>&1; rm -rf "$W"' EXIT
cp "$BIN" "$W/samurai"
docker run --rm -i -v "$W":/w archlinux:base bash -s <<'SRC'
set +e
pacman -Sy --noconfirm --needed age openssh tar >/dev/null 2>&1
age-keygen -o /w/key.txt 2>/dev/null; grep -o 'age1[a-z0-9]*' /w/key.txt > /w/recipient
echo stealth-src > /etc/hostname
useradd -m -u 1000 -s /bin/bash g; echo 'g:pw-from-old' | chpasswd
ssh-keygen -A >/dev/null; ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2}' > /w/fp.src
mkdir -p /var/lib/tailscale; printf '{"_machinekey":"fake"}' > /var/lib/tailscale/tailscaled.state; chmod 600 /var/lib/tailscale/tailscaled.state
sha256sum /var/lib/tailscale/tailscaled.state | cut -d' ' -f1 > /w/ts.src
mkdir -p /etc/NetworkManager/system-connections; printf '[connection]\nid=home\n[wifi-security]\npsk=secret\n' > /etc/NetworkManager/system-connections/home.nmconnection; chmod 600 /etc/NetworkManager/system-connections/home.nmconnection
printf '[Service]\nExecStart=/bin/true\n[Install]\nWantedBy=multi-user.target\n' > /etc/systemd/system/fake-comfy.service
su g -c 'mkdir -p ~/.ssh ~/.mozilla/firefox/abc.default ~/.config/foo && ssh-keygen -q -t ed25519 -N "" -f ~/.ssh/id_ed25519 && echo hist > ~/.mozilla/firefox/abc.default/places.sqlite && printf "[Profile0]\nPath=abc.default\n" > ~/.mozilla/firefox/profiles.ini && echo cfg > ~/.config/foo/rc'
cd /w && SUDO_USER=g ./samurai migrate export --dry-run --recipient /w/recipient | tee /w/plan.txt >/dev/null
SUDO_USER=g ./samurai migrate export --out /w/bundle.age --recipient "$(cat /w/recipient)" --only config,identity,services.system-custom,apps.browser,apps.dotfiles > /w/export.txt
stat -c '%a' /w/bundle.age > /w/mode
SRC
cat "$W/export.txt"
echo "bundle mode: $(cat "$W/mode")"
docker run --rm -i -v "$W":/w archlinux:base bash -s <<'DST'
set +e
pacman -Sy --noconfirm --needed age openssh tar >/dev/null 2>&1
ssh-keygen -A >/dev/null
cd /w
./samurai migrate import /w/bundle.age --identity /w/key.txt --dry-run > /w/dry.txt 2>&1 || echo DRY-RC=$?
[ ! -e /home/g ] && [ ! -e /var/lib/tailscale/tailscaled.state ] && echo "DRY-RUN-CHANGED-NOTHING=yes"
./samurai migrate import /w/bundle.age --identity /w/key.txt > /w/imp1.txt 2>&1 || echo IMPORT1-RC=$?
./samurai migrate import /w/bundle.age --identity /w/key.txt > /w/imp2.txt 2>&1 || echo IMPORT2-RC=$?
echo "HOSTKEY-SAME=$([ "$(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2}')" = "$(cat /w/fp.src)" ] && echo yes || echo no)"
echo "TS-SAME=$([ "$(sha256sum /var/lib/tailscale/tailscaled.state | cut -d' ' -f1)" = "$(cat /w/ts.src)" ] && echo yes || echo no) mode=$(stat -c %a /var/lib/tailscale/tailscaled.state)"
echo "USER=$(getent passwd g | cut -d: -f3) PW-SAME=$(echo pw-from-old | su g -c 'true' 2>/dev/null; grep -c '^g:\$' /etc/shadow)"
echo "OWNER=$(stat -c %U:%a /home/g/.ssh/id_ed25519) FF=$(cat /home/g/.mozilla/firefox/abc.default/places.sqlite) CFG=$(cat /home/g/.config/foo/rc)"
echo "NM=$(stat -c %a /etc/NetworkManager/system-connections/home.nmconnection) UNIT=$(test -f /etc/systemd/system/fake-comfy.service && echo yes)"
echo "HOSTNAME=$(cat /etc/hostname)"
ls /var/lib/samurai/migrate
DST
echo "--- dry";  cat "$W/dry.txt"; echo "--- first"; cat "$W/imp1.txt"; echo "--- second"; cat "$W/imp2.txt"
