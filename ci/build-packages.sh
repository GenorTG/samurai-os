#!/usr/bin/env bash
# Builds the packages under pkgbuilds/. Runs INSIDE a throwaway archlinux
# container as root; used by ci/build-repo.sh (signed release builds) and
# ci/build-pkgs.sh (unsigned test builds) so both build identically.
#
# Usage (in the container): /src/ci/build-packages.sh <out-dir>
# Mounts: /src (repository, read-only), /srcdest (download cache, optional)
# Env:
#   SAMURAI_PKGREL_OVERRIDE  monotonic pkgrel for samurai-tools/samurai-release
#   SAMURAI_PUBLISHED_URL    set: reuse already published files for unchanged versions
#   SAMURAI_ONLY             space-separated package names (default: all)
set -euo pipefail

out="${1:?usage: build-packages.sh <out-dir>}"
id builder >/dev/null 2>&1 || useradd -m builder
mkdir -p /srcdest /build "$out"
chown builder /srcdest /build

selected() {
    [ -z "${SAMURAI_ONLY:-}" ] && return 0
    case " $SAMURAI_ONLY " in *" $1 "*) return 0 ;; esac
    return 1
}

cd /build
for src in /src/pkgbuilds/*/; do
    pkg="$(basename "$src")"
    selected "$pkg" || continue
    # /build is a persistent volume (ci/cache.sh): keep src/ (cargo target, cargo-home, cmake build)
    # between runs, refresh everything else. tar/cp keep mtimes, so unchanged files stay unchanged.
    mkdir -p "$pkg"
    [ -n "${SAMURAI_CLEAN_BUILD:-}" ] && rm -rf "$pkg"/src
    find "$pkg" -mindepth 1 -maxdepth 1 ! -name src -exec rm -rf {} +
    cp -a "$src". "$pkg/"
    cp -a /src/LICENSE "$pkg/LICENSE"
    if [ "$pkg" = samurai-tools ]; then
        pacman -S --noconfirm --needed rust >/dev/null
        # the Rust CLI replaces the shell dispatcher (updates/samurai stays for the live ISO)
        mkdir -p "$pkg/toolbox"
        tar -C /src/toolbox --exclude=target --exclude=./gui -cf - . | tar -C "$pkg/toolbox" -xf -
        # every name here must also appear in samurai-tools' source=() list: makepkg
        # resolves those from the package directory, and the repository tree is mounted
        # read-only at /src, so the build has to stage each one.
        for name in samurai-update samurai-snap samurai-rescue samurai-apps samurai-adopt samurai-desktop samurai-channel samurai-notifier samurai-maintenance validate-interventions.py \
                    samurai-notifier.service samurai-notifier.timer \
                    samurai-health.service samurai-health.timer \
                    95-samurai-boot.hook samurai-hw-fingerprint.service \
                    96-samurai-secureboot.hook samurai-secureboot.initcpio samurai-secureboot-bless.service; do
            cp -a "/src/updates/$name" "$pkg/"
        done
        cp -a /src/updates/interventions/. "$pkg/"
        cp -a /src/catalog/garuda-setup-wizard.toml /src/catalog/samurai.toml "$pkg/"
        cp -a /src/installer/samurai-profile-plan /src/ci/chaotic-bootstrap.sh "$pkg/"
        cp -a /src/iso/airootfs/usr/share/samurai/chaotic-key.asc "$pkg/chaotic-key.pubkey"
    fi
    if [ "$pkg" = samurai-desktopd ]; then
        pacman -S --noconfirm --needed rust >/dev/null
        mkdir -p "$pkg/desktopd"
        tar -C /src/desktopd --exclude=target -cf - . | tar -C "$pkg/desktopd" -xf -
    fi
    if [ "$pkg" = samurai-chess ]; then
        pacman -S --noconfirm --needed rust >/dev/null
        mkdir -p "$pkg/chess"
        tar -C /src/chess --exclude=target -cf - . | tar -C "$pkg/chess" -xf -
    fi
    if [ "$pkg" = samurai-passkeys ]; then
        pacman -S --noconfirm --needed rust git clang pkgconf tpm2-tss >/dev/null
        mkdir -p "$pkg/passkeys"
        tar -C /src/passkeys --exclude=target -cf - . | tar -C "$pkg/passkeys" -xf -
        cp -a /src/docs/PASSKEYS.md "$pkg/passkeys/PASSKEYS.md"
    fi
    if [ "$pkg" = samurai-stockfish ]; then
        pacman -S --noconfirm --needed unzip >/dev/null
    fi
    if [ "$pkg" = samurai-chwd ]; then
        pacman -S --noconfirm --needed rust clang git lua pciutils libusb >/dev/null
    fi
    if [ "$pkg" = samurai-toolbox-gui ]; then
        pacman -S --noconfirm --needed cmake ninja qt6-base qt6-declarative >/dev/null
        cp -a /src/toolbox/gui "$pkg/gui"
    fi
    if [ "$pkg" = samurai-migrate ]; then
        # Qt app + a static (musl) samurai CLI beside it: installs on any Arch-based distro
        pacman -S --noconfirm --needed cmake ninja qt6-base qt6-declarative rust rust-musl musl >/dev/null
        cp -a /src/toolbox/gui "$pkg/gui"
        mkdir -p "$pkg/toolbox"
        tar -C /src/toolbox --exclude=target --exclude=./gui -cf - . | tar -C "$pkg/toolbox" -xf -
    fi
    if [ "$pkg" = whatsie ]; then
        pacman -S --noconfirm --needed git cmake qt6-base qt6-declarative qt6-location qt6-svg \
            qt6-tools qt6-webchannel qt6-webengine >/dev/null
    fi
    if [ -n "${SAMURAI_PKGREL_OVERRIDE:-}" ] && \
       { [ "$pkg" = samurai-tools ] || [ "$pkg" = samurai-release ]; }; then
        sed -i "s/^pkgrel=.*/pkgrel=$SAMURAI_PKGREL_OVERRIDE/" "$pkg/PKGBUILD"
    fi
    find "$pkg" ! -user builder -exec chown builder {} +
    echo "==> makepkg $pkg"
    # --nodeps: runtime depends on our own packages (samurai-release ->
    # samurai-tools) cannot be installed from a repo this very run creates;
    # build dependencies of the compiled packages are installed above
    su builder -c "cd /build/$pkg && SRCDEST=/srcdest makepkg -df --noconfirm"
    set -- /build/"$pkg"/*.pkg.tar.zst   # .sig files are created by the signing step
    # spec 02 step 4: namcap lint (advisory; its exit code is not a verdict)
    if command -v namcap >/dev/null; then
        su builder -c "cd /build/$pkg && namcap PKGBUILD $* 2>&1 | head -n 60 | sed 's/^/    namcap: /'" || true
    fi
    for built in "$@"; do
        # never change the bytes behind an already published file name (stable channel)
        if [ -n "${SAMURAI_PUBLISHED_URL:-}" ]; then
            /src/ci/reuse-published "$built" "$SAMURAI_PUBLISHED_URL"
        fi
        cp -v "$built" "$out/"
        if [ -f "$built.sig" ]; then cp -v "$built.sig" "$out/"; fi
    done
    rm -rf "/build/$pkg"/pkg "/build/$pkg"/*.pkg.tar.zst*   # keep src/ for the next run
done
