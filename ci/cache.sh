#!/usr/bin/env bash
# Sourced by ci/build-*.sh: shared build caches (Genor 2026-12-15: never rebuild from scratch).
#   samurai-pacman-cache   /var/cache/pacman/pkg   every package pacman fetched, reused by all builds
#   samurai-pkg-build      /build                  per-package makepkg trees: cargo target/, cargo-home, cmake build/
#   samurai-iso-target     /tmp/target             cargo target of the live-medium samurai CLI
#   samurai-builder:latest prebuilt image (ci/builder-image.sh) with every makedepends installed
# Clean one package from scratch: SAMURAI_CLEAN_BUILD=1. Drop everything: ci/cache.sh purge.

samurai_builder_image() {
    if [ -n "${SAMURAI_BUILD_IMAGE:-}" ]; then echo "$SAMURAI_BUILD_IMAGE"
    elif docker image inspect samurai-builder:latest >/dev/null 2>&1; then echo samurai-builder:latest
    else echo archlinux:base-devel; fi
}
# shellcheck disable=SC2034  # read by the scripts that source this file
samurai_pacman_cache=(-v samurai-pacman-cache:/var/cache/pacman/pkg)
# shellcheck disable=SC2034
samurai_pkg_cache=(-v samurai-pacman-cache:/var/cache/pacman/pkg -v samurai-pkg-build:/build)

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
    purge) docker volume rm samurai-pacman-cache samurai-pkg-build samurai-iso-target ;;
    size) docker system df -v 2>/dev/null | grep -E '^(VOLUME|samurai-(pacman-cache|pkg-build|iso-target))' ;;
    *) echo "usage: ci/cache.sh purge|size" >&2; exit 2 ;;
    esac
fi
