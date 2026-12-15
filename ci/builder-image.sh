#!/usr/bin/env bash
# Build samurai-builder:latest: archlinux:base-devel plus every toolchain and makedepends the
# [samurai] packages and the ISO build install, so no run pays for installing them.
# Rebuild when a PKGBUILD gains a makedepends (the scripts still `pacman -S --needed` as a safety net),
# or now and then to refresh the base: ci/builder-image.sh
set -euo pipefail
ctx="$(mktemp -d)"; trap 'rm -rf "$ctx"' EXIT
cat > "$ctx/Dockerfile" <<'EOF'
FROM archlinux:base-devel
RUN pacman-key --init && pacman -Syu --noconfirm --needed \
      namcap rust rust-musl musl gcc clang git lua pciutils libusb unzip python archiso \
      cmake ninja pkgconf tpm2-tss qt6-base qt6-declarative qt6-location qt6-svg qt6-tools \
      qt6-webchannel qt6-webengine \
    && pacman -Scc --noconfirm
EOF
docker build -t samurai-builder:latest "$ctx"
docker image ls samurai-builder:latest
