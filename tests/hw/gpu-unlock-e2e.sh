#!/usr/bin/env bash
# The gpu-unlock user flow with the REAL stable-repo packages, CachyOS kernel and builder, in an
# UNPRIVILEGED throwaway container: the "card" is a fake /sys/bus/pci tree, the boot menu a file.
# No module can be loaded from here, nothing built leaves the container (ADR-0008).
#
# Usage: tests/hw/gpu-unlock-e2e.sh <dir with the fixed samurai-tools + samurai-gpu-unlock>
# Downloads the ~350 MB NVIDIA archive twice.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
pkgs="$(realpath "${1:?directory with the fixed packages}")"
work="$repo_root/build/hwtest/gpu-unlock"
rm -rf "$work"
for m in desktop-gtx1070 desktop-rtx3090; do
    python3 "$repo_root/tests/hw/fake_machine.py" "$repo_root/tests/hw-fixtures/$m.hw" "$work/$m"
done
cp -r "$work/desktop-rtx3090" "$work/live"
mv "$work/live/pci/devices/0000:01:00.0" "$work/card-away"     # start without an NVIDIA card

docker run --rm -i --name "samurai-gpu-unlock-e2e-$$" \
    -v "$work/live/pci":/sys/bus/pci:ro -v "$work/live":/live -v "$work/desktop-rtx3090":/rtx3090:ro \
    -v "$work/desktop-gtx1070":/gtx1070:ro -v "$pkgs":/fixed:ro -v "$repo_root":/repo:ro \
    -e OWNER="$(id -u):$(id -g)" archlinux:base-devel bash -es <<'EOS'
set -euo pipefail
trap 'chown -R "$OWNER" /live' EXIT
say() { printf '\n==> %s\n' "$*"; }
fail() { echo "E2E FAIL: $*" >&2; tail -30 /tmp/step.log >&2 || true; exit 1; }
refused() { # command, expected text
    if "${@:2}" >/tmp/step.log 2>&1; then fail "not refused: ${*:2}"; fi
    grep -q -- "$1" /tmp/step.log || fail "refusal of '${*:2}' lacks '$1'"
    grep -E 'refused|missing|Nothing' /tmp/step.log | head -3
}
modules() {
    for d in /usr/lib/modules/*/; do
        [ -f "$d/pkgbase" ] || continue
        echo "$(cat "$d/pkgbase") headers=$([ -f "$d/build/Makefile" ] && echo yes || echo no) module=$(find "$d" -name 'gpu_unlock.ko*' | head -1)"
    done
}

pacman-key --init >/dev/null 2>&1
pacman -Syu --noconfirm >/dev/null
FPR=882DCFE48E2051D48E2562ABF3B607488DB35A47
curl -fsSL --retry 4 -o /tmp/ck.db https://mirror.cachyos.org/repo/x86_64/cachyos/cachyos.db
kr=$(bsdtar -tf /tmp/ck.db | grep -o '^cachyos-keyring-[^/]*' | head -1)
curl -fsSL --retry 4 -o /tmp/ck.pkg.tar.zst "https://mirror.cachyos.org/repo/x86_64/cachyos/$kr-any.pkg.tar.zst"
pacman -U --noconfirm /tmp/ck.pkg.tar.zst >/dev/null
pacman-key --populate archlinux cachyos >/dev/null 2>&1
pacman-key --lsign-key "$FPR" >/dev/null 2>&1
SFPR=DFE8C148C042AA3C199AAEA08436E12731EDD3FA
pacman-key --add /repo/iso/airootfs/usr/share/samurai/build-key.txt >/dev/null 2>&1
pacman-key --lsign-key "$SFPR" >/dev/null 2>&1
# the order of the installed system: Arch, CachyOS, then [samurai] (stable)
{
    printf '\n[cachyos]\nSigLevel = Required DatabaseOptional\n'
    sed -n '/^\[cachyos\]/,/^\[chaotic/p' /repo/installer/pacman.conf.target | grep '^Server'
    printf '[samurai]\nSigLevel = Required DatabaseRequired\nServer = https://github.com/GenorTG/samurai-repo/releases/download/x86_64\n'
} >> /etc/pacman.conf
pacman -Sy >/tmp/step.log 2>&1 || fail "databases"

say "1. stable repository: tools install, CachyOS kernel without headers, managed driver userspace"
pacman -S --noconfirm samurai-tools linux-cachyos nvidia-utils >/tmp/step.log 2>&1 || fail "install"
pacman -Q samurai-tools linux-cachyos nvidia-utils
mkdir -p /boot/limine
printf 'timeout: 3\n\n/Samurai OS (linux-cachyos)\n    protocol: linux\n    path: boot():/vmlinuz-linux-cachyos\n    cmdline: root=UUID=fixture rw\n    module_path: boot():/initramfs-linux-cachyos.img\n' > /boot/limine/limine.conf

say "2. no NVIDIA card"
samurai hw gpu-unlock status
refused "no compatible NVIDIA card" samurai hw gpu-unlock build --yes
refused "no NVIDIA card here has a gpu-unlock recipe" samurai hw gpu-unlock enable --yes

say "3. faked RTX 3090; published build"
cp -r /rtx3090/pci/devices/0000:01:00.0 /live/pci/devices/
samurai hw gpu-unlock status
refused "not installed" samurai hw gpu-unlock enable --yes
rc=0; samurai hw gpu-unlock build --yes >/tmp/step.log 2>&1 || rc=$?
grep -E 'will run|samurai-gpu-unlock-build:' /tmp/step.log
echo "PUBLISHED build rc=$rc"; modules; pacman -Q samurai-gpu-unlock gpu-unlock-dkms gpu-unlock-firmware || true

say "4. fixed packages"
pacman -U --noconfirm /fixed/samurai-tools-*.pkg.tar.zst /fixed/samurai-gpu-unlock-*.pkg.tar.zst >/tmp/step.log 2>&1 || fail "fixed packages"
pacman -Rns --noconfirm gpu-unlock-dkms gpu-unlock-firmware >/tmp/step.log 2>&1 || pacman -R --noconfirm gpu-unlock-dkms gpu-unlock-firmware >/tmp/step.log 2>&1 || true
pacman -Qq linux-cachyos-headers 2>/dev/null && pacman -R --noconfirm linux-cachyos-headers >/dev/null
pacman -Qq dkms >/dev/null 2>&1 || pacman -S --noconfirm dkms git zstd python openssl pciutils >/tmp/step.log 2>&1
refused "kernel headers are missing" samurai-gpu-unlock-build
samurai hw gpu-unlock build --dry-run
samurai hw gpu-unlock build --yes >/tmp/step.log 2>&1 || fail "fixed build"
grep -E 'will run|samurai-gpu-unlock-build:' /tmp/step.log
modules; dkms status
rel=$(basename "$(dirname "$(grep -l '^linux-cachyos$' /usr/lib/modules/*/pkgbase)")")
modinfo -k "$rel" -F vermagic gpu_unlock || fail "no module for the CachyOS kernel"

say "5. enable and disable per card, with an unsupported second card"
mkdir /live/pci/devices/0000:02:00.0
cp -r /gtx1070/pci/devices/0000:01:00.0/. /live/pci/devices/0000:02:00.0/
echo 'PCI_SLOT_NAME=0000:02:00.0' > /live/pci/devices/0000:02:00.0/uevent
refused "no gpu-unlock recipe" samurai hw gpu-unlock enable --yes --card 0000:02:00.0
refused "not an NVIDIA display card" samurai hw gpu-unlock enable --yes --card 0000:55:00.0
refused "not currently targeted" samurai hw gpu-unlock disable --yes --card 0000:01:00.0
grep -q gpu_unlock /boot/limine/limine.conf && fail "a refusal wrote the boot menu"
samurai hw gpu-unlock enable --yes
grep -q 'cmdline: root=UUID=fixture rw gpu_unlock.targets=0000:01:00.0$' /boot/limine/limine.conf || fail "targets: $(cat /boot/limine/limine.conf)"
samurai hw gpu-unlock status
samurai hw gpu-unlock disable --yes
grep -q gpu_unlock /boot/limine/limine.conf && fail "disable left the parameter"
# /sys/module here is the HOST kernel's and says nothing about this run; loading is impossible
# anyway (no CAP_SYS_MODULE in an unprivileged container)
echo GPU-UNLOCK-E2E-OK
EOS
