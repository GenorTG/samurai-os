#!/usr/bin/env bash
# The migration's shrink on real partitions, in image files only (tests/disk/loop_shrink.py).
# Privileged container for loop devices; needs docker, not root.
set -euo pipefail
repo=$(cd "$(dirname "$0")/../.." && pwd)
. "$repo/ci/cache.sh"
work=${1:-$repo/.tmp/loop-shrink}
mkdir -p "$work"
# a fixed name: a second run fails at once instead of sharing loop devices and files
docker run --rm --name samurai-loop-shrink --init --privileged -v /dev:/dev -v /run/udev:/run/udev:ro "${samurai_pacman_cache[@]}" \
    -v "$repo":/repo:ro -v "$work":/work "$(samurai_builder_image)" bash -c '
    pacman -Sy --noconfirm --needed btrfs-progs dosfstools parted python >/dev/null 2>&1
    trap "rm -rf /work/*" EXIT
    python3 -B /repo/tests/disk/loop_shrink.py'
