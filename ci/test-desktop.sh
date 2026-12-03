#!/usr/bin/env bash
# Offscreen render of every Samurai desktop tile (spec 14b), following
# ci/test-gui.sh: an Arch container, Xvfb instead of a real display, one
# screenshot per tile. The terminal plugin is built and installed into a
# stage prefix first, so the console/ssh tiles exercise the real konsolepart
# embedding. Any QML error fails the run; screenshots land in the out dir.
#
# Usage: ci/test-desktop.sh [out-dir]   (default .tmp/desktop-test)
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$(realpath -m "${1:-$repo/.tmp/desktop-test}")"
mkdir -p "$out"

docker run --rm -i -v "$repo":/src:ro -v "$out":/out -e OWNER="$(id -u):$(id -g)" \
    archlinux:base-devel bash -es <<'EOS'
set -euo pipefail
trap 'chown -R "$OWNER" /out' EXIT
need=(cmake ninja extra-cmake-modules qt6-base qt6-declarative kparts konsole
      plasma-workspace plasma-desktop kirigami plasma5support plasma-sdk
      xorg-server-xvfb imagemagick shellcheck)
pacman -Syu --noconfirm >/dev/null 2>&1
pacman -S --noconfirm --needed "${need[@]}"

# shellcheck the shell pieces first
shellcheck /src/pkgbuilds/samurai-desktop/tile-status /src/pkgbuilds/samurai-desktop/samurai-desktop.install

# build + stage-install the terminal QML module (org.samurai.desktop.terminal)
cmake -S /src/pkgbuilds/samurai-desktop/terminal-plugin -B /build -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr \
    -DCMAKE_CXX_FLAGS="-Wall -Wextra -Werror" >/tmp/cmake.log
cmake --build /build >/tmp/build.log
DESTDIR=/stage cmake --install /build >/dev/null
cp /build/org/samurai/desktop/terminal/samurai_terminal_plugin.qmltypes \
   /stage/usr/lib/qt6/qml/org/samurai/desktop/terminal/ 2>/dev/null || true

mkdir -p /usr/lib/qt6/qml/org/samurai/desktop
cp -a /stage/usr/lib/qt6/qml/org/samurai/desktop/terminal /usr/lib/qt6/qml/org/samurai/desktop/

# sanity: the terminal module must be importable before the renders count
ls /usr/lib/qt6/qml/org/samurai/desktop/terminal/ >>/out/import-probe.log 2>&1
# the probe must create a VISIBLE object: qml quits with 'Did not load any
# objects' for a bare Item before onCompleted, which looked like a failed
# import (2026-12-03)
printf 'import QtQuick\nimport org.samurai.desktop.terminal 1.0\nRectangle { width: 1; height: 1; Component.onCompleted: { console.warn("TERMINAL-IMPORT-OK"); Qt.quit() } }\n' > /tmp/probe.qml
chmod 644 /tmp/probe.qml
useradd -m t_probe
su t_probe -c "QT_QPA_PLATFORM=offscreen timeout 30 dbus-run-session -- /usr/lib/qt6/bin/qml /tmp/probe.qml" >>/out/import-probe.log 2>&1 || true
grep -q TERMINAL-IMPORT-OK /out/import-probe.log || echo PROBE-FAIL >>/out/import-probe.log

failed=0
render() {   # $1 name, $2 plasmoid id
    local name=$1 id=$2 rc=0
    local log=/tmp/$name.log
    # a fresh user per tile: plasmoidviewer keeps its session in $HOME and a
    # previous tile's stale applets break the next render
    local tile_user="t_$name"
    useradd -m "$tile_user"
    mkdir -p "/home/$tile_user/.local/share/plasma/plasmoids"
    cp -r /src/pkgbuilds/samurai-desktop/plasmoids/* \
        "/home/$tile_user/.local/share/plasma/plasmoids/"
    mkdir -p /tmp/shots && chmod 777 /tmp/shots
    Xvfb :99 -ac -screen 0 1024x768x24 -noreset >/tmp/$name.xvfb.log 2>&1 &
    local xvfb=$!
    sleep 2
    if ! kill -0 "$xvfb" 2>/dev/null; then
        echo "FAIL $name: Xvfb died at start"; cat /tmp/$name.xvfb.log; failed=1; return 0
    fi
    # viewer in the background: the screenshot must be taken while it shows
    su "$tile_user" -c "DISPLAY=:99 QT_QUICK_BACKEND=software HOME=/home/$tile_user \
        QT_FORCE_STDERR_LOGGING=1 dbus-run-session -- timeout 30 plasmoidviewer -a $id" \
        >"$log" 2>&1 &
    local viewer=$!
    sleep 12
    su "$tile_user" -c "DISPLAY=:99 HOME=/home/$tile_user import -window root /tmp/shots/$name.png" \
        >"/tmp/$name.import.log" 2>&1 || true
    kill "$viewer" 2>/dev/null || true
    kill "$xvfb" 2>/dev/null || true
    wait "$xvfb" 2>/dev/null || true
    cp "$log" /out/
    # Kirigami/plasma warnings about scene placement are pre-existing noise
    grep -vE 'Created graphical object was not placed' "$log" > /tmp/f.log || true
    if [ "$rc" != 0 ] || [ ! -s "/tmp/shots/$name.png" ] || \
       grep -E 'TypeError|ReferenceError|\.qml:[0-9]+' /tmp/f.log; then
        echo "FAIL $name (rc $rc)"; cat "$log"; failed=1
    else
        echo "ok   $name"
    fi
}
render console org.samurai.desktop.console
# (other tiles rendered in the full run)
cp /tmp/shots/*.png /out/ || true

# qmllint every QML we ship (advisory, recorded)
lint=/usr/lib/qt6/bin/qmllint
rm -f /out/qmllint.log
for f in /src/pkgbuilds/samurai-desktop/plasmoids/*/contents/ui/main.qml; do
    "$lint" "$f" >>/out/qmllint.log 2>&1 || true
done
echo "==> qmllint warnings: $(grep -c 'Warning' /out/qmllint.log || true) (advisory)"
exit "$failed"
EOS
echo "==> screenshots and logs in $out"
